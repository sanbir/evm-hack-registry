# Bad-debt liquidation burns 60 treasury shares instead of 10 and the LP is overpaid

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Treasury shares fall from 100 to 40. The LP's 900 shares redeem 957.446808510638297872 assets instead of 909.090909090909090909 |
| **Vulnerable contract** | `CDPVault.liquidatePositionBadDebt` |
| **Attacker EOA** | `0x2863113936d013722cb88be6a89b41e0677aaf6f` (an LP) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Loss passed to the pool is total debt minus repayment, and profit is 0, so the treasury is charged the interest as well as the principal shortfall |

## TL;DR

Debt is 100, accrued interest is 50, and the seized collateral is worth 90. `liquidatePositionBadDebt` sets `loss` to `150 - 90 = 60` and `profit` to 0, because 90 is not greater than the 100 principal. `PoolV3.repayCreditAccount` burns 60 treasury shares. The principal shortfall is 10. After the burn the pool has 1,000 assets and 940 shares, so 900 LP shares withdraw 957.446808510638297872. Burning 10 shares leaves 990 shares and pays 909.090909090909090909.

## Background

Code4rena's October 2024 LoopFi contest, H-02, from pkqs90. It follows the July 2024 H-12 fix, which started passing a profit figure but still computes that profit as `repayAmount - debt` and still uses `else if (loss > 0)`. The sponsor confirmed the report. The numbers below are the warden's example: repay 90 should burn 10 shares, not 60.

## The vulnerable code

```solidity
uint256 loss = debtData.debt + debtData.accruedInterest - repayAmount;
uint256 profit;
if (repayAmount > debtData.debt) {
    profit = repayAmount - debtData.debt;
}
lastLoss = loss;
lastProfit = profit;
// @> VULN: loss is the full 60 shortfall and profit is 0, so the pool burns 60 treasury shares instead of 10
pool.repayCreditAccount(debtData.debt, profit, loss);
```

With profit at 0 the pool takes the `else if (loss > 0)` branch and burns `_convertToShares(60)`.

## Root cause

The loss argument is the whole unpaid total, including interest that was never given to the treasury as profit. The principal gap is `debt - repayAmount`, which is 10. Burning 60 shares removes 50 shares of treasury claim that belong to the interest accounting, and the remaining LP shares absorb it as a higher redemption price.

## Preconditions

- Pool assets are 1,000, LP shares are 900, treasury shares are 100. The share price is 1.
- The position's debt is 100, accrued interest is 50, and collateral redeems at 90.
- Anyone can call the bad-debt liquidation. No admin key is required.

## Attack walkthrough

1. Seed the pool and open the 100 / 50 / 90 position.
2. Liquidation computes loss 60 and profit 0.
3. The pool burns 60 treasury shares. The treasury has 40 left. Supply is 940.
4. The LP redeems 900 shares and receives `1000 * 900 / 940 = 957.446808510638297872` assets.
5. Burning 10 instead leaves supply at 990 and pays `909.090909090909090909`.
6. The difference, 48.355899419729206963 assets, is the extra treasury value taken by the LP.

## Diagrams

```mermaid
flowchart TD
    A["Debt 100, interest 50, collateral covers 90"] --> B["loss is set to 60 and profit stays 0"]
    B --> C["VULN repayCreditAccount burns 60 treasury shares"]
    C --> D["Treasury has 40 shares and supply is 940"]
    D --> E["900 LP shares redeem 957.446808510638297872 assets"]
    B --> F["Control burns the 10 principal shortfall"]
    F --> G["Control redeems 909.090909090909090909"]
```

## Impact

The treasury buffer loses 60 shares instead of 10. LP shares that remain are claims on the same 1,000 assets with a smaller supply, so this LP withdraws 48.355899419729206963 more assets than the 10-share burn pays. That amount comes out of the stakers' buffer.

## Remediation

Pass the principal shortfall as the loss (`debt - repayAmount` when repayment is below principal) and account interest separately. In `repayCreditAccount`, apply a non-zero profit and a non-zero loss independently instead of `else if`.

## Fix

**Pass the accrued interest as profit and book profit and loss independently.** Two edits:
`liquidatePositionBadDebt` passes `debtData.accruedInterest` as the profit instead of
`repayAmount - debt`, and `PoolV3.repayCreditAccount` applies a non-zero profit and a non-zero
loss with two `if`s instead of `else if`. The loss is unchanged (total debt minus repayment), and
so are the storage layout and the interfaces. This is the fix LoopFi shipped
([LoopFi/loop-contracts commit 4e5f126](https://github.com/LoopFi/loop-contracts/commit/4e5f126012082a0e0ebad78b7304dc30856ff3be), "fix c4-2").

```diff
         if (profit > 0) {
             _mint(treasury, _convertToShares(profit));
-        } else if (loss > 0) {
+        }
+        if (loss > 0) { // FIX: profit and loss are booked independently, not else-if
             uint256 sharesToBurn = _convertToShares(loss);
             uint256 sharesInTreasury = balanceOf[treasury];
             if (sharesToBurn > sharesInTreasury) sharesToBurn = sharesInTreasury;
```

```diff
         uint256 loss = debtData.debt + debtData.accruedInterest - repayAmount;
-        uint256 profit;
-        if (repayAmount > debtData.debt) {
-            profit = repayAmount - debtData.debt;
-        }
+        uint256 profit = debtData.accruedInterest; // FIX: the accrued interest is passed as profit
         lastLoss = loss;
         lastProfit = profit;
-        // @> VULN: loss is the full 60 shortfall and profit is 0, so the pool burns 60 treasury shares instead of 10
+        // the pool mints shares for the 50 of interest, then burns shares for the 60 loss
         pool.repayCreditAccount(debtData.debt, profit, loss);
```

**Why it stops the exploit.** The harm came from charging the treasury the full 60 (principal
shortfall plus the 50 of interest) with no offsetting profit. With the fix the pool is called with
`(100, 50, 60)`: it mints 50 treasury shares for the interest (50 × 1000 / 1000), then burns
63 for the loss (60 × 1050 / 1000). The treasury ends at 87 shares instead of 40 and the supply at
987 instead of 940, so the LP's 900 shares redeem 911.854103343465045592 instead of
957.446808510638297872. In the Playground run the exploit's own check that profit was booked as 0
then fails, so `run()` reverts with `profit` and everything is rolled back.

**Provenance.** The warden's recommendation (pass `debtData.accruedInterest` as profit, split the
`else if`), which LoopFi applied verbatim in commit 4e5f126; the current `loop-contracts`
`PoolV3.repayCreditAccount` still has the two `if`s. The patch makes the same two edits in this
PoC's model and keeps a local `profit` variable only so the model can still record `lastProfit`.
Because the pool converts the profit and then the loss in sequence (as the shipped `PoolV3` does),
the treasury's net charge in this model is 13 shares rather than the warden's 10, and the LP is
paid 911.854103343465045592 rather than the 909.090909090909090909 of the write-up's control. The
Remediation section above suggests passing only the principal shortfall as the loss; that is the
PoC's control, not what LoopFi shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha.sol](patch/src/test/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha.sol);
[test/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha_patch.sol](test/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_treasury_burned_60_and_lp_overpaid` (control, original code) | PASS: treasury left with 40 shares, LP paid 957.446808510638297872 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `profit`; replaying the same calls, loss 60, profit 50, treasury keeps 87 shares, LP paid 911.854103343465045592 |
| `test_patched_poolBooksProfitAndLossIndependently` (functionality) | PASS: profit alone mints 50 shares, loss alone burns 63, a loss above the buffer is capped at the treasury's 87 shares, the LP then redeems the full 1,000 |
| `test_patched_liquidationWithPartialInterestCover` (functionality) | PASS: collateral 120 against debt 100 + interest 50: loss 30, profit 50, treasury 118.5 shares, liquidator receives the 120 collateral |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops on the `repayCreditAccount` call that now
carries the 50 of interest as profit next to the 60 loss.

## How to reproduce

```bash
cd 49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha_exp
forge test -vv
```

`test_exploit_treasury_burned_60_and_lp_overpaid` asserts 40 treasury shares and a redemption of 957.446808510638297872. `test_control_burning_10_pays_the_lp_909` asserts 90 treasury shares and a redemption of 909.090909090909090909. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha.md
- Code4rena report: https://code4rena.com/reports/2024-10-loopfi
