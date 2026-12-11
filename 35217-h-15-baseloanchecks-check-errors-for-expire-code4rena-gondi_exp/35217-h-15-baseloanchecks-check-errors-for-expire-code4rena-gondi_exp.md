# Gondi — the exact expiry second is both liquidatable and still live

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/liquidation-logic

> **Reproduction:** cheatcode-free local synthetic. `_baseLoanChecks` uses `<` and liquidation uses `>`. Full trace: [output.txt](output.txt). PoC: [test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi_exp.sol](test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi.md -->
<!-- date: 2024-04 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/lending` · `sector/nft` · `platform/code4rena` · `has/github` · `severity/high` · `vuln/dos/frozen-funds` · `vuln/logic/liquidation-logic` · `impact/loss-of-funds/locked-funds` · `novelty/variant` · `misassumption/math-is-safe` · `fix/redesign-logic` · genome: `frozen-funds` · `liquidation-logic` · `locked-funds` · `variant` · `dos-resistance` · `liquidation-underwater` · `timestamp-dependence`

## Key info

| | |
|---|---|
| **Protocol** | Gondi MultiSourceLoan |
| **Finding** | Code4rena 2024-04 Gondi H-15, AuditVault 35217 |
| **Vulnerable code** | `MultiSourceLoan._baseLoanChecks` |
| **Harm** | 1,000 WETH stays in the auction. Settlement of loan id 1 reverts after that id is replaced at the exact expiry second |
| **Chain** | local synthetic |

## TL;DR

The loan expires when `startTime + duration` equals `block.timestamp`. `_baseLoanChecks` reverts only when that sum is strictly less than the timestamp, so the equal second is still treated as live. Liquidation reverts only when the expiry is strictly greater than the timestamp, so the same second is already due. Both calls succeed. Liquidation opens an auction and leaves the loan hash in place. `addNewTranche` then deletes loan id 1 and writes id 2. `settle(1)` reverts because the hash is gone. The 1,000 WETH bid remains in the auction and the lender is unpaid. The corrected `<=` check reverts `addNewTranche` on that second, and settlement then pays the lender the full 1,000 WETH.

## The vulnerable code

Audited comparisons. Liquidation is due when expiry is not strictly in the future. The loan check is expired only when expiry is strictly in the past. The equal second satisfies neither revert.

```solidity
uint256 expirationTime = loan.startTime + loan.duration;
if (expirationTime > block.timestamp) {
    revert("not due");
}

// @> VULN: strict < treats the exact expiry second as still live. Liquidation uses >.
if (loan.startTime + loan.duration < block.timestamp) {
    revert("expired");
}
// FIX: if (loan.startTime + loan.duration <= block.timestamp) revert("expired");
```

This run uses `startTime = 0`, `duration = 1`, and `block.timestamp = 1`. `1 > 1` is false and `1 < 1` is false.

## Root cause

The two checks are not complements. One uses `>` and the other uses `<`. Equality is accepted by both. The report's sequence is then possible: open the auction without clearing the hash, replace the loan through a path that still passes `_baseLoanChecks`, and leave settlement unable to find loan id 1.

## Preconditions

A loan whose `startTime + duration` equals the current timestamp. The hash is stored and is not deleted by liquidation. The attacker can call both `liquidate` and `addNewTranche` in that same block. A 1,000 WETH bid is posted into the auction. No timestamp warp is used. Forge and the playground both run this block at timestamp 1.

## Attack walkthrough

1. The loan is seeded at id 1. Expiry is exactly `block.timestamp`.
2. `liquidate` does not revert. 1,000 WETH is transferred into the auction. The hash for id 1 is still stored.
3. `addNewTranche` hits `_baseLoanChecks`. The `<` comparison does not revert. Id 1 is deleted and id 2 is written.
4. `settle(1)` reverts because the hash is empty. The revert is caught so the bid is not unwound.
5. The auction still holds 1,000 WETH. The lender's balance is 0.

The control uses `<=`. `addNewTranche` reverts with `expired`. The hash for id 1 remains. `settle` pays the lender 1,000 WETH and the auction balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Expiry equals this block timestamp"] --> B["Liquidation check uses greater-than and opens the auction"]
    B --> C["1000 WETH bid sits in the auction"]
    C --> D["Loan check uses less-than and still passes"]
    D --> E["addNewTranche deletes loan id 1"]
    E --> F["settle of id 1 reverts"]
    F --> G["1000 WETH stays locked in the auction"]
```

## Impact

The lender is not paid the 1,000 WETH bid. That 1,000 WETH remains in the auction because settlement of the liquidated id reverts. The NFT loan id the auction was opened against no longer exists. The same second, with the corrected comparison, pays the lender and empties the auction.

## Remediation

Change the loan expiry check from `<` to `<=`, matching the mitigation Gondi applied, so the second liquidation treats as due is already expired for every other loan call.

## Fix

**Treat the exact expiry second as expired in `_baseLoanChecks`.** The loan check now reverts
with `expired` when `startTime + duration <= block.timestamp` instead of `<`, the exact complement
of liquidation's `expirationTime > block.timestamp`. Only that comparison (and its comment)
changes; storage layout, interfaces and liquidation are untouched. This is the fix Gondi shipped
("Strict -> `<=`", confirmed in the [Code4rena mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/93)).

```diff
     function _baseLoanChecks(uint256 loanId, Loan memory loan) private view {
         require(loanHash[loanId] == hashLoan(loan), "loan");
-        // @> VULN: strict < treats the exact expiry second as still live. Liquidation uses >.
-        if (loan.startTime + loan.duration < block.timestamp) {
+        // FIX: <= makes the exact expiry second expired here too, the complement of liquidation's >.
+        if (loan.startTime + loan.duration <= block.timestamp) {
             revert("expired");
         }
     }
```

**Why it stops the exploit.** The attack needs `addNewTranche` to pass `_baseLoanChecks` on the
same second that liquidation already treats as due, so it can delete loan id 1 while its auction
is open. With `<=`, `1 <= 1` is true and `addNewTranche` reverts with `expired`; the revert rolls
back the whole `run()`, so the auction holds 0 WETH, the loan is not mutated and no replacement
id 2 exists. Run step by step, liquidation at the expiry second still opens the auction, the
tranche is refused, loan id 1 keeps its hash and `settle(1)` pays the lender the full 1,000 WETH.

**Provenance.** Gondi's fix (pixeldaogg/florida-contracts PR #380, branch `fix/26`, a private
repo) changes the same comparison in `MultiSourceLoan._baseLoanChecks` from `<` to `<=`; the
mitigation review quotes the shipped line and marks it confirmed. It matches the audit's
Recommended Mitigation, applied here to the PoC's `_baseLoanChecks`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi.sol](patch/src/test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi.sol);
[test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi_patch.sol](test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exact_expiry_locks_the_bid` (control, original code) | PASS: `settle(1)` reverts, 1,000 WETH stays in the auction, lender gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expired`; auction holds 0 WETH, loan not mutated, no id 2 |
| `test_patched_liquidationAtExpirySettlesToLender` (functionality) | PASS: liquidation at expiry works, tranche refused, `settle(1)` pays the lender 1,000 WETH |
| `test_patched_liveLoanStillTakesTranche` (functionality) | PASS: a loan expiring next second is `not due` for liquidation and still takes a new tranche |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed loan contract. "Go to the fix" stops on the `<=` check that now
reverts `addNewTranche`.

## How to reproduce

```bash
cd 35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi.md
- Code4rena report: https://code4rena.com/reports/2024-04-gondi
- Finding issue: https://github.com/code-423n4/2024-04-gondi-findings/issues/26
- Loan checks: https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/loans/MultiSourceLoan.sol
