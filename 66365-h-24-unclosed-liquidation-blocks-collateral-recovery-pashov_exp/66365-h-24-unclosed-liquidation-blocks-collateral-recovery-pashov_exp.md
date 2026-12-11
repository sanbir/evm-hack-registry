# Regnum Aurum: closeLiquidation reverts on an expired grace period even though the debt is 0

> **Vulnerability classes:** `vuln/logic/liquidation-logic` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 80 crvUSD of collateral stays in the pool. Debt is 0. Withdraw reverts |
| **Vulnerable contract** | `LendingPool.closeLiquidation` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, optimizer 200 |
| **Bug class** | Grace deadline is checked before the debt |

## TL;DR

After a liquidation the borrower must repay and then call `closeLiquidation` inside the grace period. The grace check runs first. If the borrower repays and comes back after the deadline, `closeLiquidation` reverts `GracePeriodExpired` even though `rawDebtBalance` is 0. `isUnderLiquidation` stays true, so `withdrawAsset` reverts `CannotWithdrawUnderLiquidation`. This run loads that post-deadline state: start time 0, grace length 0, debt 0, 80 crvUSD posted. Both calls revert. The 80 stays in the pool.

## Background

Pashov Audit Group, Regnum Aurum, May 2025, finding H-24. The Hardhat test warps 72 hours, repays, warps one more second, and expects `GracePeriodExpired`. A local `run()` cannot warp. The position is stored already past the deadline, which is the state of the user's next transaction in that test. The comparison is the report's comparison: `block.timestamp > liquidationStartTime + liquidationGracePeriod`. At Foundry's timestamp 1 and at the playground timestamp, `timestamp > 0` is true.

## The vulnerable code

```solidity
if (block.timestamp > position.liquidationStartTime + liquidationGracePeriod) {
    revert("GracePeriodExpired"); // @> VULN: debt is not read before the grace deadline
}
if (!position.isInsured) revert("NotInsured");
uint256 positionDebt = position.rawDebtBalance;
if (positionDebt > 0) revert("DebtNotZero");
position.isUnderLiquidation = false;
```

```diff
- if (block.timestamp > position.liquidationStartTime + liquidationGracePeriod) {
+ if (position.rawDebtBalance > 0 && block.timestamp > position.liquidationStartTime + liquidationGracePeriod) {
      revert("GracePeriodExpired");
  }
```

## Root cause

The deadline gates the function before the debt is read. A zero-debt insured position that missed the window can never clear the flag. Withdrawal checks the flag and does not check the debt.

## Preconditions

- The position is insured, under liquidation, and the grace deadline is already behind `block.timestamp`.
- Debt has been repaid. Here it is stored as 0.
- 80 crvUSD of collateral is still booked on the position.

## Attack walkthrough

1. The pool takes 80 crvUSD onto the expired position.
2. The borrower calls `closeLiquidation`. It reverts `GracePeriodExpired`.
3. The borrower calls `withdrawAsset`. It reverts because the flag is still set.
4. The pool still holds 80 crvUSD. The borrower balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Debt is 0 and the grace deadline has passed"] --> B["Borrower calls closeLiquidation"]
    B --> C["VULN: GracePeriodExpired before the debt is read"]
    C --> D["isUnderLiquidation stays true"]
    D --> E["withdrawAsset reverts"]
    E --> F["80 crvUSD stays in the pool"]
```

## Impact

The borrower cannot withdraw 80 crvUSD of collateral after repaying. The report also notes `liquidateBorrower` reverts when debt is 0, so the stability-pool path cannot clear the position either. The collateral is stuck.

## Remediation

Read the debt first. If it is 0, skip the grace check and clear `isUnderLiquidation`, which is the diff in the report.

## Fix

**Enforce the grace deadline only while the position still owes debt.** The grace check in
`closeLiquidation` gains one condition, `position.rawDebtBalance > 0`. The insurance check, the
debt check and the flag reset after it are unchanged, and so are the storage layout and the
interface.

```diff
     function closeLiquidation() external {
         Position storage position = positions[msg.sender];
-        if (block.timestamp > position.liquidationStartTime + liquidationGracePeriod) {
-            revert("GracePeriodExpired"); // @> VULN: debt is not read before the grace deadline
+        if (position.rawDebtBalance > 0 && block.timestamp > position.liquidationStartTime + liquidationGracePeriod) {
+            revert("GracePeriodExpired"); // FIX: the deadline only applies while debt is still owed
         }
         if (!position.isInsured) revert("NotInsured");
         uint256 positionDebt = position.rawDebtBalance;
```

**Why it stops the exploit.** The harm is a repaid position that can never leave liquidation:
debt 0, deadline passed, `closeLiquidation` reverts, so `withdrawAsset` keeps the 80 crvUSD. With
the fix the expired deadline does not apply to a zero-debt position. `closeLiquidation` clears
`isUnderLiquidation`, so the run's own check that the close fails reverts with `closed` and the
whole run is rolled back. Rebuilding the same expired, zero-debt position on the patched pool, the
borrower closes it and withdraws all 80 crvUSD; the pool keeps 0. A position that still owes debt
past the deadline still reverts `GracePeriodExpired`.

**Provenance.** Pashov Audit Group's recommendation for H-24: bypass the grace-period check when
the position's debt is zero. The report's sample diff tests `postionDebt`, which the function only
declares after the grace check, so the patch reads `position.rawDebtBalance` in the condition
instead (the same value the debt check reads). No shipped fix could be checked: the report's
markdown is no longer at its `pashov/audits` path and the Regnum Aurum contracts repository is
private.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov.sol](patch/src/test/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov.sol);
[test/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov_patch.sol](test/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_zero_debt_still_cannot_close_or_withdraw` (control, original code) | PASS: debt 0, both calls revert, flag still set, 80 crvUSD stays in the pool |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `closed`; the same expired zero-debt position then closes and the borrower withdraws 80 crvUSD, pool 0 |
| `test_patched_graceDeadlineStillEnforcedWithDebt` (functionality) | PASS: with 5 crvUSD of debt, past the deadline the close reverts `GracePeriodExpired`; inside a 72 hour window it reverts `DebtNotZero`; withdraw stays blocked |
| `test_patched_closeInsideWindowThenWithdraw` (functionality) | PASS: zero debt inside a 72 hour window, close clears the flag and withdraw returns 80 crvUSD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the grace check that no longer applies
to the zero-debt position.

## How to reproduce

```bash
cd 66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov_exp
forge test -vv
```

`test_zero_debt_still_cannot_close_or_withdraw` asserts both reverts, debt 0, the flag still set, and 80 ether of collateral in the pool.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Reduced from the `LiquidationProxy.closeLiquidation` and `LendingPool.withdrawAsset` quotes in that report
