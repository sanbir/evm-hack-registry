# RAAC: burn clears 121 of debt after the borrower pays 110

> **Vulnerability classes:** `vuln/arithmetic/precision-loss` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 11 of accrued interest is forgiven. A 121 debt is cleared by a 110 repayment |
| **Vulnerable contract** | `DebtToken.burn` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | repayment ignores the usage-index increase and burns unscaled units |

## TL;DR

`DebtToken.burn` takes the repayment `amount` and an `index`. When the stored user index is behind the index passed in, it computes `balanceIncrease` and then executes `amount = amount`. `_burn` subtracts that unscaled amount. A borrower minted 110 at index 1.0 owes 121 after the index moves to 1.1. Burning 110 wipes the scaled balance. The reserve receives 110 and the borrower keeps 11.

## The vulnerable code

```solidity
balanceIncrease = userBalance.rayMul(borrowIndex) - userBalance.rayMul(_indexOf[from]);
amount = amount; // @> VULN: accrued balanceIncrease is computed and then discarded
_burn(from, amount); // burns the unscaled repayment, not amountScaled
```

The fix burns `amount.rayDiv(borrowIndex)` (100 in this case) and leaves the 11 of interest outstanding.

## Root cause

Interest lives in the usage index, not in a second balance update. The scaled balance minted at 1.0 is 110. Burning 110 of those units zeroes the position, including the interest `balanceOf` was already showing. The self-assignment drops the only value that described that interest.

## Preconditions

- Debt was minted at index `1e27`.
- `getNormalizedDebt` is `1.1e27` when `burn` runs.
- The caller repays the original 110, not the current 121.

## Attack walkthrough

1. Mint 110 for the borrower at index 1.0. Scaled balance is 110.
2. Raise the pool index to 1.1. `balanceOf` is 121.
3. Fund the borrower with 121 of cash and call `burn(borrower, 110, 1.1)`.
4. The interest branch runs and discards `balanceIncrease`.
5. `_burn` subtracts 110. Scaled balance is 0. Debt is 0.
6. The reserve pulls 110. The borrower still holds 11.

## Diagrams

```mermaid
flowchart TD
    A["Mint 110 of debt at index 1.0"] --> B["Index moves to 1.1 and balanceOf is 121"]
    B --> C["burn is called with the original 110"]
    C --> D["VULN assigns amount = amount and drops balanceIncrease"]
    D --> E["Unscaled 110 is burned and the debt is 0"]
    E --> F["Reserve receives 110 and the borrower keeps 11"]
```

## Impact

Lenders are short 11 on this position. The books show no remaining debt, so the interest cannot be collected later. Repeating the pattern at a higher index forgives a larger fraction of each repayment.

## Remediation

Fetch the current index inside `burn`, add `balanceIncrease` only when it is the interest the user still owes, and `_burn` the `rayDiv` of the amount actually paid. A full repayment must pass the current `balanceOf`, not the principal from an earlier index.

## Fix

**Burn the repayment in scaled units at the current usage index.** `burn` reads the pool's
normalized debt once, uses it for the interest check, the stored user index and the conversion
`amount.rayDiv(borrowIndex)`, and passes that scaled amount to `_burn`. The no-op
`amount = amount` is gone. The storage layout and the external interface are unchanged (the
`index` argument is still accepted but no longer used).

```diff
         uint256 userBalance = balanceOf(from);
         uint256 balanceIncrease = 0;
-        if (_indexOf[from] != 0 && _indexOf[from] < index) {
-            uint256 borrowIndex = LendingPool(reservePool).getNormalizedDebt();
-            balanceIncrease = userBalance.rayMul(borrowIndex) - userBalance.rayMul(_indexOf[from]); // @> VULN: this interest is computed and then discarded
-            amount = amount;
+        uint256 borrowIndex = LendingPool(reservePool).getNormalizedDebt(); // FIX: the current index, the one balanceOf uses
+        if (_indexOf[from] != 0 && _indexOf[from] < borrowIndex) {
+            balanceIncrease = userBalance.rayMul(borrowIndex) - userBalance.rayMul(_indexOf[from]); // reported only
+            // FIX: amount is not adjusted: userBalance already includes the accrued interest
         }
 
-        _indexOf[from] = uint128(index);
+        _indexOf[from] = uint128(borrowIndex);
 
         if (amount > userBalance) {
             amount = userBalance;
         }
 
-        uint256 amountScaled = amount.rayDiv(index);
+        uint256 amountScaled = amount.rayDiv(borrowIndex); // FIX: repayment converted to scaled units at the current index
 
         if (amountScaled == 0) revert("InvalidAmount");
 
-        _burn(from, amount); // burns the unscaled repayment, not amountScaled
+        _burn(from, amountScaled); // FIX: burn scaled units, so the interest above the repayment stays owed
         return (amount, totalSupply(), amountScaled, balanceIncrease);
```

**Why it stops the exploit.** The harm is `_burn` subtracting the raw 110 from a scaled balance
of 110, which zeroes a 121 debt. With the fix the 110 repayment becomes 110 / 1.1 = 100 scaled
units; the scaled balance goes from 110 to 10, and `balanceOf` still shows 11 owed. The run's
check `require(debtAfter == 0, "debt not forgiven")` reverts, so the whole run is rolled back.
Replaying the same steps without that check leaves exactly 11 of debt after the 110 repayment.

**Provenance.** The finding's recommendation: read the usage index inside `burn`, scale with it,
and burn `amountScaled`. Its sample diff also burns `amount + balanceIncrease` and keeps writing
the removed `index` parameter. `balanceOf` already includes the accrued interest, so adding
`balanceIncrease` would charge it twice; the patch takes only the scaling part and stores the
index it used. No fix commit for this finding was found; RAAC's later code (the
[Guardian contest snapshot](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/main/contracts/core/tokens/DebtToken.sol))
replaced this `DebtToken` with per-position debt accounting.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod.sol](patch/src/test/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod.sol);
[test/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod_patch.sol](test/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_forgives_accrued_interest` (control, original code) | PASS: debt 121, 110 paid, debt left 0, borrower keeps 11 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `debt not forgiven`; replayed, 100 scaled units are burned and 11 of debt remains |
| `test_patched_repaymentsSettleAtCurrentIndex` (functionality) | PASS: 20 of 50 repaid at index 1.0 leaves 30; at 1.1 a 121 debt minus 55 leaves 66; an overpayment is capped at 66 and clears the position |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops in `_burn`, where 100 scaled units are
subtracted instead of the raw 110.

## How to reproduce

```bash
cd 57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod_exp
forge test -vv
```

`test_exploit_forgives_accrued_interest` asserts debt 121, cash pulled 110, debt left 0, borrower keeps 11. `test_control_scaled_burn_leaves_the_interest` shows that burning the scaled 100 would leave 11 of debt.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod.md
- Contest: https://codehawks.cyfrin.io/c/2025-02-raac
- Quoted source: https://github.com/Cyfrin/2025-02-raac/blob/89ccb062e2b175374d40d824263a4c0b601bcb7f/contracts/core/tokens/DebtToken.sol#L181-L214
