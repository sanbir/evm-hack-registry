# Licredity — proxy-based self-liquidation creates bad debt for lenders

> **Vulnerability classes:** vuln/access-control/insufficient-guard · vuln/logic/liquidation-manipulation · vuln/loss-of-funds/bad-debt

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp.sol](test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a position owner self-liquidates their own deliberately-underwater position to mint an unbacked liquidation top-up, extracting base token that lenders can no longer redeem (socialized bad debt) |
| **Protocol** | [Licredity](https://licredity.com) v2.0 — lending (position/liquidation core) |
| **Vulnerable code** | `Licredity.seize` — the self-seize guard `if (position.owner == msg.sender) revert CannotSeizeOwnPosition()` |
| **Bug class** | Insufficient guard: checks only the immediate caller, bypassable by routing the seize through a proxy contract |
| **Finding** | Cyfrin — Licredity v2.0, 2025-09 · #62347 · reporter **Immeas** |
| **Report** | [2025-09-01-cyfrin-licredity-v2.0.md](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The real Licredity
is a Uniswap-v4 singleton; the PoC keeps the vulnerable `seize` owner-check verbatim
(selector `0x7c474390`) and a faithful reduction of the top-up accounting so the
socialized bad debt becomes a measurable token loss.

---

## TL;DR

1. `Licredity.seize` tries to stop an owner from profitably self-liquidating with
   `if (position.owner == msg.sender) revert CannotSeizeOwnPosition()`.
2. This checks **only the immediate caller**. Routing the seize through a helper
   ("proxy") contract makes `msg.sender` the helper, so the guard passes.
3. The owner opens a position with a little collateral, borrows against it to make
   it **underwater** (all inside one `unlock`), then self-seizes via the proxy.
4. `seize` mints a top-up of **2× the deficit** as **unbacked** debt fungible into
   the position ("to encourage seizure", socialized onto lenders), restoring its
   apparent health and returning ownership to the attacker.
5. The attacker cashes out — 0.5 token of honest collateral becomes **1.5 token**
   (+1.0 conjured from nothing). The pool now backs the lender's 10-token claim
   with only 9 token: a 1-token unrecoverable loss equal to the attacker's gain.

---

## The vulnerable code

The insufficient guard (verbatim, `Licredity.seize`):

```solidity
// prevents owner from purposely causing a position to be underwater then profit from seizing it
// require(position.owner != msg.sender, CannotSeizeOwnPosition());
if (position.owner == msg.sender) {           // @> only checks the direct caller
    assembly ("memory-safe") {
        mstore(0x00, 0x7c474390)              // 'CannotSeizeOwnPosition()'
        revert(0x1c, 0x04)
    }
}
```

The unbacked top-up it mints on an underwater position (verbatim):

```solidity
if (value < debt) {
    topup = _deficitToTopup(debt - value);    // 2x the deficit
    _mint(address(this), topup);              // unbacked debt fungible — socialized bad debt
    position.debtFungibleCollateral += topup;
    totalDebt += topup;
    value += topup;
}
```

The proxy that bypasses the guard (finding's PoC, verbatim):

```solidity
contract AttackerSeizer {
    function seize(uint256 positionId) external {
        licredity.seize(positionId, msg.sender); // msg.sender in seize is THIS proxy, not the owner
    }
}
```

---

## Root cause

The guard equates "owner self-liquidating" with "owner is the direct `msg.sender`".
An owner-controlled helper contract breaks that equivalence: it is a distinct
`msg.sender` while still acting for the owner. Combined with a liquidation top-up
that mints unbacked value, the owner can manufacture profit at the lenders' expense.

## Preconditions

- The owner can deploy a helper contract (permissionless).
- `seize` pays an underwater position a top-up funded by socialized bad debt (the
  protocol's intended liquidation subsidy).
- A lender-funded pool exists (the value at risk).

## Attack walkthrough

From [output.txt](output.txt), with a lender who has funded 10 token (pool solvent 10:10):

1. Attacker opens a position and deposits **0.5 token** of collateral.
2. Inside `unlock`, borrows **1.0** debt fungible → position underwater (0.5 < 1.0).
3. Calls `seize` via the `AttackerSeizer` proxy — the `owner == msg.sender` guard is
   **false** (owner is the router, caller is the proxy), so it does not revert.
4. `seize` mints `2 × (1.0 − 0.5) = 1.0` unbacked top-up into the position and
   returns ownership to the attacker.
5. Attacker repays from the topped-up collateral, withdraws the freed base token, and
   redeems the borrowed fungible — ending with **1.5 token**.
6. **HARM:** attacker +1.0 token (from nothing); the pool holds only **9 token**
   against the lender's **10-token** claim — a 1-token unrecoverable loss (the
   socialized bad debt). A control test confirms a *direct* self-seize reverts with
   `CannotSeizeOwnPosition()` — proving the proxy is what bypasses the guard.

## Diagrams

```mermaid
flowchart TD
    A[Lender funds pool: 10 token backs 10 claim] --> B[Attacker opens position, deposits 0.5 token]
    B --> C[Inside unlock: borrow 1.0 -> position underwater 0.5 < 1.0]
    C --> D[Call seize via AttackerSeizer proxy]
    D --> E{position.owner == msg.sender?}
    E -- No: caller is the proxy, not the owner --> F[Guard bypassed]
    F --> G[seize mints 2x deficit = 1.0 unbacked top-up into the position]
    G --> H[Attacker cashes out: 0.5 -> 1.5 token]
    H --> I[Pool left with 9 token vs lender's 10 claim = 1 token bad debt]
```

```mermaid
sequenceDiagram
    participant O as Owner (AttackerRouter)
    participant P as AttackerSeizer (proxy)
    participant L as Licredity
    O->>L: open + deposit 0.5, unlock
    O->>L: increaseDebtShare(1.0) -> underwater
    O->>P: seize(id)
    P->>L: seize(id, recipient = owner)
    Note over L: owner != msg.sender(proxy) -> guard passes
    Note over L: mint 2x deficit = 1.0 unbacked top-up
    O->>L: repay + withdraw + redeem
    Note over O,L: attacker +1.0 token#59; lenders -1.0 (bad debt)
```

## Remediation

Do not rely on `msg.sender` alone. Additionally forbid seizing a position that the
owner interacted with earlier in the same `unlock` (or track the position's owner at
`unlock` entry), so an owner cannot self-liquidate through any caller. (The exact
fix is out of scope for this reduced repro.)

## Fix

**Refuse to seize a position already touched in the current unlock.** `seize` no longer
asks whether the caller is the owner. It reverts with `CannotSeizeRegisteredPosition()`
when the position was already registered earlier in the same `unlock`, by a borrow, a
seize, or any other call that registers it. No state variable, no other function and no
external signature changes. This is the fix Licredity shipped
([PR #57](https://github.com/Licredity/licredity-v1-core/pull/57/files), commit
[`e9490bb`](https://github.com/Licredity/licredity-v1-core/commit/e9490bb3f82fdd829288a76af5d421c10570e6ba)).

```diff
-        // prevents owner from purposely causing a position to be underwater then profit from seizing it
-        // side effect is that positions cannot be seized by owner contract, such as non-fungible position manager, which is acceptable
-        // require(position.owner != msg.sender, CannotSeizeOwnPosition());
-        if (position.owner == msg.sender) {
+        // prevents owner from purposely degrading a position to be underwater then profit from seizing it
+        // either directly or through a third party contract
+        // require(!_isRegistered(positionId), CannotSeizeRegisteredPosition());
+        if (_isRegistered(positionId)) {
             assembly ("memory-safe") {
-                mstore(0x00, 0x7c474390) // 'CannotSeizeOwnPosition()'
+                mstore(0x00, 0x4c2e8700) // 'CannotSeizeRegisteredPosition()'
                 revert(0x1c, 0x04)
             }
         }
@@
+    /// @notice Whether the position was already touched (registered) in the current unlock.
+    ///         Mirrors Locker.isRegistered in the real fix.
+    function _isRegistered(uint256 positionId) internal view returns (bool) {
+        for (uint256 i = 0; i < registered.length; ++i) {
+            if (registered[i] == positionId) return true;
+        }
+        return false;
+    }
```

**Why it stops the exploit.** The attack only pays if the owner both makes the position
underwater and seizes it inside one `unlock`. The borrow (`increaseDebtShare`) registers
the position for the end-of-unlock health check. When the `AttackerSeizer` proxy then calls
`seize`, the position is already registered, so `seize` reverts with
`CannotSeizeRegisteredPosition()`. Who the caller is no longer matters. The revert unwinds the
whole `unlock`: no 1.0 top-up is minted, the pool keeps all 10 token behind the lender's
10-token claim, and the attacker ends with the 0.5 token it started with (instead of 1.5).

**Provenance.** Licredity's commit `e9490bb` replaces the `position.owner == msg.sender`
check with `Locker.isRegistered(bytes32(positionId))`, a read of the transient-storage
registration set, and renames the error to `CannotSeizeRegisteredPosition()`. Cyfrin
verified the fix. Cyfrin's recommendation had been to keep the owner check and add the
registration check; Licredity dropped the owner check, and this patch follows the shipped
code. The reduced model in this PoC stores registrations in the `registered` storage array
rather than in transient storage, so `_isRegistered` loops over that array in place of
`Locker.isRegistered`.

**Verified with Foundry.** Patched source:
[patch/src/test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy.sol](patch/src/test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy.sol);
tests:
[test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_patch.sol](test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_patch.sol).

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_seize_ownPosition_using_external_contract` (control, original code) | PASS: the proxy seize succeeds; attacker 0.5 → 1.5 token, pool 10 → 9 token |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `CannotSeizeRegisteredPosition()`; pool keeps 10 token, attacker keeps 0.5, no debt or top-up booked |
| `test_patched_liquidatorSeizesUnderwaterPosition` (functionality) | PASS: a position that went underwater in an earlier transaction (debt 0.8, collateral marked down to 0.5) is seized by a third party as the first step of its `unlock`; it gets the 0.6 top-up and the new owner |
| `test_patched_borrowWorksAndHealthyPositionNotSeizable` (functionality) | PASS: borrowing inside `unlock` still works, and a healthy position still reverts with `PositionIsHealthy()` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the `seize` check that finds the
position already registered by the attacker's borrow and reverts.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_directSelfSeize_isBlocked            (control: direct self-seize reverts)
#   test_seize_ownPosition_using_external_contract (attack: proxy bypass; attacker +1, lender -1)
```

PoC source: [test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp.sol](test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp.sol)
— the verbatim vulnerable `seize` owner-check plus the finding's
`AttackerSeizer`/`AttackerRouter` PoC and a control test.

> Note: the 2× top-up factor and 1:1 debt-fungible/token pool economics are
> reduced-model assumptions (real Licredity is a Uniswap-v4 singleton, out of
> scope), so the exact +1.0 / −1.0 magnitudes validate the model; the bug class
> (proxy bypass of the self-seize guard → owner captures the liquidation subsidy →
> socialized bad debt) and the verbatim vulnerable line are faithful.

---

*Reference: finding **#62347** by **Immeas** in the [Cyfrin Licredity v2.0 review (Sep 2025)](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy.md)*
