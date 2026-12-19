# Phi — Reentrancy in creating Creds allows an attacker to steal all Ether from the Cred contract

> **Vulnerability classes:** vuln/reentrancy/single-function · fix/use-reentrancy-guard · novelty/known-pattern

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea_exp.sol](test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea.md -->
<!-- date: 2024-08 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `sector/launchpad` · `sector/lending` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · genome: `single-function` · `use-reentrancy-guard` · `known-pattern` · `direct-drain` · `flashloan-callback-auth` · `reentrancy-guard` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — with two or more whitelisted bonding curves, reentrancy during createCred lets an attacker buy shares cheap, overwrite the cred's curve, sell expensive, and drain nearly all Cred ETH |
| **Protocol** | [Phi](https://code4rena.com/reports/2024-08-phi) — `Cred` share trading / cred creation |
| **Vulnerable code** | `Cred._createCredInternal` / `buyShareCred` excess-ETH refund (src/Cred.sol) — no reentrancy guard; counter incremented after refund |
| **Bug class** | Reentrancy + state overwrite before counter increment |
| **Finding** | Code4rena — Phi, 2024-08 · #43397 (H-06) · reporter **rscodes** (public report features CAUsr impact) |
| **Report** | [2024-08-phi](https://code4rena.com/reports/2024-08-phi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea.md) |
| **Status** | Audit finding — confirmed by Phi. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the create-then-buy-then-increment structure and the excess-ETH refund
reentrancy surface **verbatim in spirit** (signature checks omitted — not
relevant to the reentrancy).

---

## TL;DR

1. `createCred` writes `creds[credIdCounter]`, then `buyShareCred` (auto-buy 1 share).
2. `buyShareCred` refunds excess ETH via an external call **before**
   `credIdCounter` is incremented — and there is no `nonReentrant` guard.
3. On the refund the attacker buys many more shares on the cheap curve, then
   reenters `createCred` with an expensive curve, **overwriting** the same
   `creds[credIdCounter]` slot (counter still unchanged).
4. Attacker sells the cheaply-bought shares against the expensive curve and
   drains protocol ETH.

---

## The vulnerable code

```solidity
function _createCredInternal(address creator_, address bondingCurve_) internal returns (uint256) {
    creds[credIdCounter].creator = creator_;
    creds[credIdCounter].bondingCurve = bondingCurve_;

    buyShareCred(credIdCounter, 1); // may refund excess ETH -> reentrancy

    credIdCounter += 1; // NOT reached during reentrancy
    return credIdCounter - 1;
}

function buyShareCred(uint256 credId_, uint256 amount_) public payable {
    // ...
    uint256 excessPayment = msg.value - price;
    if (excessPayment > 0) {
        // @> VULN: external refund before counter increment / without reentrancy guard
        (bool ok, ) = msg.sender.call{value: excessPayment}("");
        require(ok, "refund failed");
    }
}
```

---

## Root cause

Effects (cred field writes) and interactions (ETH refund) happen before the
critical counter increment, with no reentrancy guard. A second `createCred` on
the same open `credIdCounter` overwrites `bondingCurve`, so shares bought under
one price function are sold under another.

## Preconditions

- At least two whitelisted bonding curves with materially different prices.
- Cred holds ETH from other share buyers (protocol liquidity).
- Attacker can pass createCred checks (signatures omitted in synthetic; real
  attack prepares signed create data for both curves).

## Attack walkthrough

From [output.txt](output.txt):

1. Seed Cred with 50 ETH of protocol liquidity; whitelist cheap (0.001 ETH/share)
   and expensive (0.05 ETH/share) curves.
2. Attacker `createCred(cheap)` with excess ETH → refund reenters.
3. On reentry: buy 1000 shares cheaply (~1 ETH).
4. Nested `createCred(expensive)` overwrites the same credId's bonding curve.
5. Sell ~1000 shares at 0.05 ETH each → ~50 ETH drained from Cred.
6. Proceeds swept to the Exploit contract.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant C as Cred
    participant Ch as CheapCurve
    participant Ex as ExpensiveCurve

    A->>C: createCred cheap + excess ETH
    C->>Ch: getBuyPrice 1 share
    C-->>A: refund excess
    A->>C: buyShareCred 1000 shares cheap
    C-->>A: refund excess
    A->>C: createCred expensive (same credId)
    Note over C: overwrites bondingCurve
    C-->>A: refund excess
    A->>C: sellShareCred 1000 @ expensive
    C-->>A: ~50 ETH drained
```

```mermaid
flowchart TD
    CR["createCred cheap"] --> BUY["buyShareCred refunds excess"]
    BUY --> R1["reenter: buy many shares cheap"]
    R1 --> R2["reenter: createCred expensive"]
    R2 --> OW{"credIdCounter incremented?"}
    OW -->|"No @> VULN"| OV["overwrite bondingCurve"]
    OW -->|"Yes fixed"| SAFE["new credId, no overwrite"]
    OV --> SELL["sell shares at expensive price"]
    SELL --> D["drain Cred ETH"]
```

## Impact

As soon as more than one bonding curve is whitelisted (an expected product
direction), nearly the entire Cred balance can be drained, repeatedly. Confirmed
by Phi; selected for the public report for its severe multi-curve impact.

## Sources

- [AuditVault finding #43397](https://github.com/Auditware/AuditVault/blob/main/findings/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea.md)
- [Code4rena report 2024-08-phi](https://code4rena.com/reports/2024-08-phi)
- Reduced source: [code-423n4/2024-08-phi](https://github.com/code-423n4/2024-08-phi) `@ 8c0985f` `src/Cred.sol` (`_createCredInternal`, `buyShareCred`)

## Fix

**Guard buyShareCred and sellShareCred with nonReentrant.** This is the fix Phi shipped on the live Cred: [`_handleTrade`](https://github.com/PHI-LABS-INC/phi-box-contract/blob/main/src/Cred.sol#L598-L607) is `nonReentrant`, and both buy and sell go through that function. The reduction has no `_handleTrade`, so the same guard is applied to `buyShareCred` and `sellShareCred`, using Cred's existing `locked` / `nonReentrant` / `Reentrancy` pattern. `createCred` stays unguarded, matching production. Storage layout is otherwise unchanged (`locked` is appended); the external interface is unchanged.

```diff
     address public owner;
+    uint256 private locked;
+
+    error Reentrancy();
 
     constructor() {
         owner = msg.sender;
+        locked = 1;
     }
 
+    modifier nonReentrant() {
+        if (locked != 1) revert Reentrancy();
+        locked = 2;
+        _;
+        locked = 1;
+    }
+
-    function buyShareCred(uint256 credId_, uint256 amount_) public payable {
+    function buyShareCred(uint256 credId_, uint256 amount_) public payable nonReentrant {
-    function sellShareCred(uint256 credId_, uint256 amount_) external {
+    function sellShareCred(uint256 credId_, uint256 amount_) external nonReentrant {
```

**Why it stops the exploit.** `createCred` still auto-buys 1 share, and that buy still refunds excess ETH. The refund now runs while `buyShareCred` holds the lock, so the callback's `buyShareCred` hits `nonReentrant` and reverts `Reentrancy`. The refund call fails, the outer buy reverts `refund failed`, and the run unwinds. Cred keeps the 50 ETH seed and the Exploit holds 0.

**Provenance.** Code4rena H-06 recommended `nonReentrant` on `createCred` ([report](https://code4rena.com/reports/2024-08-phi)). Phi's published Cred ([phi-box-contract `src/Cred.sol`](https://github.com/PHI-LABS-INC/phi-box-contract/blob/main/src/Cred.sol#L598-L607)) instead added `nonReentrant` to `_handleTrade`. The patch follows that shipped guard. Later production edits (`createCred` signature, nonces, `amount_`) are not part of this fix and were left out.

**Verified with Foundry.** The patched copy is [patch/src/test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea.sol](patch/src/test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea.sol); [test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea_patch.sol](test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Cred seeded with 50 ETH; Exploit holds >40 ETH after the drain |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `refund failed`; Cred still holds 50 ETH; Exploit holds 0 |
| `test_patched_createBuySellStillWork` (Cred still works) | PASS: create with excess refund, buy 10 shares, sell 5 at 0.001 ETH; 6 shares left, 0.005 ETH received |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Cred. "Go to the fix" stops on the `nonReentrant` check that rejects the re-entrant buy.
