# DYAD — Flash loan protection mechanism can be bypassed via self-liquidations

> **Vulnerability classes:** vuln/access-control/guard-bypass · vuln/logic/state-not-refreshed · vuln/flash-loan/protection-bypass

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.sol](test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — DYAD's flash-loan same-block deposit/withdraw guard, the centerpiece safeguard added in `VaultManagerV2`, is bypassable via a (self-)liquidation, re-enabling flash-loan-scale manipulation of the Kerosene collateralization mechanism |
| **Protocol** | [DYAD](https://dyadstable.org) — an over-collateralized stablecoin (DYAD) with a secondary "Kerosene" governance/collateral token whose price is derived from the system's own free collateral |
| **Vulnerable code** | `VaultManagerV2` — `deposit`/`withdraw`'s `idToBlockOfLastDeposit` same-block guard, and `liquidate()`, which calls `vault.move()` to transfer collateral between notes without refreshing the receiving note's guard marker |
| **Bug class** | A security guard keyed by an identity (note id) that a second code path (liquidation) can silently substitute without updating the guard's bookkeeping |
| **Finding** | Code4rena — DYAD, 2024-04 · #33466 · reporter **carrotsmuggler** |
| **Report** | [code4rena.com/reports/2024-04-dyad](https://code4rena.com/reports/2024-04-dyad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). DYAD confirmed the bug; the judge initially set Medium, then raised to **High** after discussion of the bypassed safeguard's centrality to `VaultManagerV2`. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. This
reduction isolates the guard-bypass **mechanism** itself — the two blamed
snippets quoted verbatim in the report's Impact section — rather than the
full multi-account Kerosene-price-manipulation narrative the report uses to
make the liquidation trigger naturally; the report itself treats that price
manipulation as *"a separate issue"* from the guard bypass documented here.

---

## TL;DR

1. `VaultManagerV2` records `idToBlockOfLastDeposit[id] = block.number` on
   every `deposit()`, and `withdraw()` reverts if that marker equals the
   current block — blocking a same-block deposit-then-withdraw on the **same**
   note id. This is the flash-loan protection the report is about.
2. `liquidate(id, to)` transfers the liquidated note's **entire** collateral
   balance to a **different** note (`to`) via `vault.move()` — but never sets
   `idToBlockOfLastDeposit[to]`.
3. So an attacker can: deposit flash-loaned collateral into note A (blocked
   from withdrawing directly, as designed) → trigger a **self-liquidation**
   of A that moves the collateral into note B → **withdraw from B in the
   same block**, because B's guard marker was never touched.
4. The full flash-loan-funded deposit-and-withdraw round trip completes
   within one block — exactly what the guard exists to prevent.

---

## The vulnerable code

The same-block guard (verbatim, from the finding's Impact section):

```solidity
//function deposit
idToBlockOfLastDeposit[id] = block.number;

//function withdraw
if (idToBlockOfLastDeposit[id] == block.number) revert DepositedInSameBlock();
```

The liquidation path that moves funds without refreshing the receiver's
marker (verbatim, from the finding's Impact section):

```solidity
function liquidate(
    uint id,
    uint to
  )
  {
    //...
    vault.move(id, to, collateral);
    //...
  }
```

## Root cause

The guard is keyed by note id and assumes the **only** way collateral enters
a note is `deposit()` — the single code path that refreshes the marker.
`liquidate()` is a second, independent code path that credits a note with
fresh collateral (via `vault.move()`) without going through `deposit()`, so
it never refreshes the guard. Any code path that can move collateral into an
account without calling `deposit()` reopens the exact flash-loan window the
guard was built to close.

## Preconditions

- The attacker controls (or can trigger the liquidation of) two notes: a
  deposit target (A) and a liquidation-receiving target (B).
- Note A can be made liquidatable within the same block the flash-loaned
  funds are deposited (in the real system, via the separately-discussed
  Kerosene price manipulation; this reduction takes "A is liquidatable" as a
  given precondition, matching the report's own framing of price
  manipulation as a distinct issue).

## Attack walkthrough

From [output.txt](output.txt):

1. Alice takes out a flashloan and deposits 1 WETH into note A.
   `idToBlockOfLastDeposit[A]` is set to the current block.
2. **Control:** Alice tries to withdraw directly from A in the same block —
   the guard correctly reverts with `DepositedInSameBlock`. The direct path
   is protected, exactly as designed.
3. Note A becomes liquidatable (via price manipulation in the real attack,
   taken as a precondition here).
4. Alice liquidates herself: `liquidate(A, B)` moves A's entire collateral
   balance to note B via `vault.move()`. `idToBlockOfLastDeposit[B]` is
   **never updated** — it still reflects whatever it was before this block.
5. Alice withdraws from B in the **same block**. Because B's marker was never
   refreshed, the guard's same-block check passes and the withdrawal
   succeeds.
6. **HARM:** Alice's WETH balance is back to the full flash-loaned amount,
   and note B ends with zero collateral — a complete deposit-then-withdraw
   round trip within a single block, achieved purely by routing the funds
   through a self-liquidation instead of a direct withdrawal.

## Diagrams

```mermaid
flowchart TD
    A["Alice deposits flash-loaned WETH into note A"] --> B["idToBlockOfLastDeposit[A] = this block"]
    B --> C["Direct withdraw from A attempted"]
    C --> D["Guard correctly BLOCKS: DepositedInSameBlock"]
    D --> E["A becomes liquidatable"]
    E --> F["VULN: liquidate(A, B) -- vault.move(A, B, collateral)"]
    F --> G["idToBlockOfLastDeposit[B] is NEVER updated"]
    G --> H["Alice withdraws from B, same block"]
    H --> I{"idToBlockOfLastDeposit[B] == this block?"}
    I -- no, never set --> J["Guard passes -- withdrawal succeeds"]
    J --> K["Harm: full deposit+withdraw round trip within one block"]
```

```mermaid
sequenceDiagram
    participant Alice
    participant Mgr as VaultManagerV2
    participant V as Vault

    Alice->>Mgr: deposit(A, 1 WETH)
    Mgr->>V: deposit(A, 1 WETH)
    Mgr->>Mgr: idToBlockOfLastDeposit[A] = block.number
    Alice->>Mgr: withdraw(A, 1 WETH)  #59 control
    Mgr--xAlice: revert DepositedInSameBlock
    Alice->>Mgr: liquidate(A, B)  #59 VULN
    Mgr->>V: move(A, B, 1 WETH)
    Note over Mgr: idToBlockOfLastDeposit[B] left untouched
    Alice->>Mgr: withdraw(B, 1 WETH)
    Mgr->>V: withdraw(B, 1 WETH, Alice)
    V->>Alice: transfer 1 WETH
    Note over Alice,V: Full round trip completed within one block
```

## Impact

- Bypasses the specific safeguard `VaultManagerV2` was migrated to add over
  `VaultManagerV1`, re-opening the flash-loan attack surface it was designed
  to close.
- Combined with the (separately-discussed) ability to manipulate Kerosene's
  price via deposits/withdrawals of free collateral, this lets an attacker
  use flash-loan-scale capital to mint DYAD at a collateralization ratio far
  weaker than the nominal 1.5x, then unwind everything within one block —
  leaving the protocol holding accounts near a 1.0x CR that are one small
  price move away from bad debt.
- Flash-loan-funded liquidation bots are common infrastructure, so this
  bypass is realistically reachable by any sufficiently capitalized actor,
  not just a sophisticated attacker with pre-existing capital.

## Fix

**Mark the receiving note as freshly deposited when liquidate() moves collateral into it.**
`liquidate()` now sets `idToBlockOfLastDeposit[to] = block.number` before `vault.move()`, the
same marker `deposit()` sets. That is the only code change (plus the comment above the
function): the storage layout, the interface and `deposit`/`withdraw` are as before. This is the
fix DYAD shipped in
[commit 39c8994](https://github.com/DyadStablecoin/contracts/commit/39c89940179f55f9529b75244f06415add5d074f).

```diff
-    // @> VULN: liquidate() moves the FULL collateral balance to `to` via
-    // `vault.move()` but never touches `idToBlockOfLastDeposit[to]` --
-    // the receiving note's flash-loan guard marker is left exactly as it
-    // was before this block, even though it just received fresh collateral.
+    // FIX (DYAD commit 39c8994): liquidate() credits `to` with collateral via
+    // `vault.move()`, so it now marks `to` like a deposit -- the receiving
+    // note cannot be withdrawn from in the same block either.
     function liquidate(uint256 id, uint256 to) external {
         require(liquidatable[id], "not liquidatable");
         uint256 collateral = vault.balanceOf(id);
+        idToBlockOfLastDeposit[to] = block.number; // FIX: `move` acts like a deposit
         vault.move(id, to, collateral);
         liquidatable[id] = false;
     }
```

**Why it stops the exploit.** The bypass relies on note B's marker staying stale after
`liquidate(A, B)` moves A's 1 WETH into B. With the fix, B carries the current block's marker
as soon as the collateral lands, so `withdraw(B, …)` in the same block reverts with
`DepositedInSameBlock`, exactly like the direct withdraw from A. In the Exploit's run the check
that B's marker is stale (`require(manager.idToBlockOfLastDeposit(ID_B) != block.number, …)`)
now fails, and the whole run reverts with `harm precondition: B's guard marker was never
refreshed`: the Exploit gets 0 WETH back in that block and nothing leaves the vault. Run step
by step without that check, the same-block `withdraw(B, 1 WETH)` reverts with
`DepositedInSameBlock` and the 1 WETH stays in note B.

**Provenance.** The finding's Recommended Mitigation (make the Kerosene price harder to
manipulate, add a mint fee) lowers the payoff but does not close the guard gap. DYAD closed it
in commit 39c8994 ("add flash loan protection for liquidatios", 2024-04-29), which adds
``lastDeposit[to] = block.number; // `move` acts like a deposit`` to `VaultManagerV2.liquidate`
before the vault moves. The same line is in DYAD's later `VaultManagerV3` and `VaultManagerV5`.
The patch applies that line to this PoC's reduced manager, whose marker keeps the contest
code's name `idToBlockOfLastDeposit`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.sol](patch/src/test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.sol);
[test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel_patch.sol](test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_selfLiquidation_bypassesFlashLoanGuard` (control, original code) | PASS: 1 WETH deposited into A, moved to B by `liquidate`, withdrawn from B in the same block; B ends at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm precondition: B's guard marker was never refreshed`; the Exploit holds 0 WETH, B holds 0 |
| `test_patched_sameBlockWithdrawAfterLiquidationReverts` (attack steps without the Exploit's check) | PASS: B is marked with the current block, `withdraw(B, 1 WETH)` reverts with `DepositedInSameBlock`, the 1 WETH stays in B |
| `test_patched_liquidationProceedsWithdrawableNextBlock` (functionality) | PASS: the liquidator withdraws the 1 WETH it received in the next block; a plain 0.4 WETH deposit is withdrawn a block later |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line in `liquidate()` that marks
note B as freshly deposited.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.md
- Original report: https://code4rena.com/reports/2024-04-dyad
- Reduced-source provenance: blamed lines quoted directly from the AuditVault
  finding, which cites `github.com/code-423n4/2024-04-dyad` commit
  `44becc2f09c3a75bd548d5ec756a8e88a345e826`,
  `src/core/Vault.kerosine.sol` (L47-L59) and
  `src/core/VaultManagerV2.sol` (L225-L226), plus the finding's own inline
  quotes of the `deposit`/`withdraw`/`liquidate` guard logic.

## Taxonomy (AuditVault)

- **genome:** spot-price, data-corruption/price-manipulation, flash-loan,
  trigger/price-manipulation, flash-loan-available, debt-accrual-update,
  flashloan-callback-auth, liquidation-underwater, frontrun-exposure,
  oracle-manipulation-resistance
- **sector:** cdp, lending, nft, nft-lending, oracle, stable, staking, token
- **severity:** high
