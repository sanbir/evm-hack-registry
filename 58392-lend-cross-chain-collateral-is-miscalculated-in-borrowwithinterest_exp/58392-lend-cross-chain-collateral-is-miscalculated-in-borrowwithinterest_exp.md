# Lend V2: cross-chain collateral is miscounted as zero in `borrowWithInterest`

> **Vulnerability classes:** vuln/logic · vuln/accounting-error · vuln/dos
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the cross-chain-collateral branch of `borrowWithInterest` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/946 -->

## Root cause

When a user borrows cross-chain from source chain A to destination chain B, the collateral record is stored on chain B with `srcEid != destEid`. But while summing that debt, `borrowWithInterest` only counts a cross-chain collateral when `destEid == currentEid && srcEid == currentEid` — a condition that can never be satisfied because `srcEid` is always different from `destEid`. The vulnerable line, reproduced verbatim from the finding:

```solidity
// LendStorage.borrowWithInterest — cross-chain-collateral branch (LendStorage.sol L497)
@> if (collaterals[i].destEid == currentEid && collaterals[i].srcEid == currentEid)
```

Because the guard is always false, the borrower's outstanding cross-chain debt is never added to `borrowedAmount`, and the function returns `0` for any live cross-chain borrow.

## Why it's exploitable here

Following the finding with a clean worked example (`borrowIndex = 1e18`, no accrual):

1. The borrower has a live cross-chain borrow recorded on the destination chain (`currentEid = 2`) with `srcEid = 1`, `destEid = 2`, `principle = 100e18`. Their true outstanding debt is `100e18 * borrowIndex / storedIndex = 100e18`.
2. `borrowWithInterest` takes the `collaterals` branch and evaluates `destEid == currentEid && srcEid == currentEid` → `2 == 2 && 1 == 2` → **false**, so nothing is added and it returns `0`.
3. The cross-chain repay path (`repayBorrowInternal`) reads that `0` and hits `require(borrowedAmount > 0, "Borrowed amount is 0")`, which reverts.
4. The borrower can never repay or close the `100e18` cross-chain borrow, and the debt is invisible to liquidity accounting.

## Attack path

```mermaid
flowchart TD
  S0["Cross-chain debt ledgers declared"]
  S1["Record the cross-chain collateral"]
  S2["borrowWithInterest tallies cross-chain debt"]
  S3["Borrows branch matches srcEid"]
  S4["Enter the collaterals branch"]
  H["Impossible condition zeroes debt — repayment reverts, 100e18 uncloseable"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L76** — Cross-chain debt ledgers declared: Setup: crossChainBorrows holds locally-originated debts and stays empty for a pure cross-chain borrow, whose record instead lives in crossChainCollaterals.
2. **L88** — Record the cross-chain collateral: Setup: addCrossChainCollateral stores the borrower's 100e18 cross-chain debt with srcEid=1 and destEid=2 (this chain), so srcEid never equals destEid.
3. **L96** — borrowWithInterest tallies cross-chain debt: borrowWithInterest sums the borrower's outstanding cross-chain debt, relying on exactly one of the two ledgers being populated on a given chain.
4. **L112** — Borrows branch matches srcEid: The crossChainBorrows branch correctly matches srcEid == currentEid, but it is skipped here because this cross-chain debt lives in the collaterals ledger.
5. **L117** — Enter the collaterals branch: Execution enters the collaterals branch, which is meant to sum exactly the cross-chain-collateral debt the borrower is now trying to repay.
6. **L120** — Impossible collateral match condition: Root cause: it needs destEid == currentEid AND srcEid == currentEid, but a cross-chain borrow always has srcEid != destEid, so it never matches and the debt counts as 0.
7. **L133** — Repayment reverts on zeroed debt: The repay path reads the debt as 0 and its require(borrowedAmount > 0) reverts, so the borrower can never repay or close a live 100e18 cross-chain borrow.

## Fix

**Count cross-chain collateral records by destination chain only.** The collaterals branch of
`LendStorage.borrowWithInterest` now includes a record when `destEid == currentEid` and no longer
also requires `srcEid == currentEid`, which no cross-chain borrow can satisfy. Only that condition
(and its comment) changes; the storage layout, the `Borrow` struct, the borrows branch and the
external interface are untouched.

```diff
         } else {
             for (uint256 i = 0; i < collaterals.length; i++) {
-                // Only include a cross-chain collateral borrow if it originated locally.
-                if (collaterals[i].destEid == currentEid && collaterals[i].srcEid == currentEid) { // @> VULN: srcEid != destEid for any cross-chain borrow, so this is ALWAYS false — the cross-chain debt is counted as 0
+                // Include every cross-chain collateral borrow recorded on this (destination) chain.
+                if (collaterals[i].destEid == currentEid) { // FIX: match on destEid only; srcEid is the other chain for every cross-chain borrow
                     borrowedAmount +=
                         (collaterals[i].principle * LTokenInterface(_lToken).borrowIndex()) / collaterals[i].borrowIndex;
                 }
```

**Why it stops the exploit.** The borrower's record on chain 2 has `srcEid = 1` and `destEid = 2`.
The old condition evaluated `2 == 2 && 1 == 2` and skipped it, so `borrowWithInterest` returned 0
and the repay guard `require(borrowedAmount > 0, "Borrowed amount is 0")` reverted. With the fix the
record matches, `borrowWithInterest` returns the full 100e18 and `repayCrossChain` passes. The PoC's
own check `require(reportedDebt == 0, ...)` then fails, so `run()` reverts with
`bug not triggered: cross-chain debt should be miscounted as 0` and nothing is booked to the
harm probe (0 DEBT instead of 100e18).

**Provenance.** The finding's mitigation
([Sherlock Lend issue #946](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/946))
only says the always-false condition must be rewritten. The sponsor marked the issue fixed in
tenfinance/Lend-V2 commit 8df0853, but that repository is private, so the shipped code could not be
checked. The patch keeps the `destEid == currentEid` half: a `crossChainCollaterals` record is
written on the destination chain, so it belongs to this chain exactly when its `destEid` is this
chain, mirroring the borrows branch's `srcEid == currentEid`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest.sol](patch/src/test/58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest.sol);
[test/58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest_patch.sol](test/58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_crossChainDebtMiscountedAsZero` (control, original code) | PASS: true debt 100e18, `borrowWithInterest` reports 0, repay reverts, 100e18 booked to the harm probe |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bug not triggered`; 0 booked to the harm probe; replaying the steps, `borrowWithInterest` reports 100e18 and `repayCrossChain` passes |
| `test_patched_crossChainDebtAccruesAndSums` (functionality) | PASS: two cross-chain borrows (from chains 1 and 3) at index 1.21e18 sum to 176e18; a borrower without debt still reads 0 and gets `Borrowed amount is 0` |
| `test_patched_sourceChainBranchUnchanged` (functionality) | PASS: on the source chain a `crossChainBorrows` record of 40e18 at index 1.5e18 reads 60e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LendStorage`. "Go to the fix" stops on the `destEid == currentEid`
check that now matches the borrower's record.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **a borrower's live 100e18 cross-chain debt is reported as 0, and their repayment reverts on the "Borrowed amount is 0" guard**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
