# USSD amountToSellUnits — a partial collateral sell moves 0 instead of 250e18

> **Vulnerability classes:** vuln/arithmetic/precision-loss · vuln/arithmetic/division-before-multiply

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl.md -->
<!-- date: 2023-05 -->

## Key info

| | |
|---|---|
| **Protocol** | USSD (Autonomous Secure Dollar) |
| **Finding** | Sherlock 2023-05 H-6, AuditVault 19135 |
| **Vulnerable code** | `USSDRebalancer.BuyUSSDSellCollateral` |
| **Harm** | The rebalancer sells 0 COLL. The corrected formula sells 250e18 COLL and raises 250e18 DAI |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

On a peg-down, `BuyUSSDSellCollateral` should sell the fraction of a collateral whose USD value equals `amountToBuyLeftUSD`. The code does that ratio as `((amountToBuyLeftUSD * 1e18 / collateralval) / 1e18) / 1e18` and multiplies by the balance. This branch only runs when `collateralval > amountToBuyLeftUSD`, so the ratio is below 1 and the inner `/ 1e18` truncates it to 0.

With 1000e18 COLL priced at one dollar and 250e18 USD still to raise, the fair size is 250e18 COLL. The audited expression sells 0. No DAI is raised. The control uses `balance * amountToBuyLeftUSD / collateralval`, sells 250e18 COLL, and receives 250e18 DAI.

## The vulnerable code

The assignment is the audited line.

```solidity
// @> VULN: the ratio is divided by 1e18 before scaling by balance, so it truncates to 0.
amountToSellUnits = IERC20Upgradeable(collateral[i].token).balanceOf(USSD)
    * ((amountToBuyLeftUSD * 1e18 / collateralval) / 1e18) / 1e18;
```

The report reduces the intended size to `balance * amountToBuyLeftUSD / collateralval`. That is what the control executes:

```solidity
amountToSellUnits = balance * amountToBuyLeftUSD / collateralval;
```

## Root cause

`amountToBuyLeftUSD` and `collateralval` are both 18-decimal USD notionals. Their ratio does not need another 1e18 of scaling. The parentheses divide that ratio by 1e18 before the balance is applied.

For this call:

- balance = 1000e18 COLL
- collateralval = 1000e18
- amountToBuyLeftUSD = 250e6 * 1e12 = 250e18
- `(250e18 * 1e18 / 1000e18) / 1e18 = 0`
- amountToSellUnits = 0
- fair = `1000e18 * 250e18 / 1000e18 = 250e18`

## Preconditions

The collateral has a non-empty `pathsell` and its USD value is greater than the USD still needed, which is the partial-sell branch. One collateral, 18 decimals, oracle price 1e18. `BuyUSSDSellCollateral` is reached from permissionless `rebalance()` when the pool price is under the peg. The reduction calls it directly with `amountToBuy = 250e6`.

## Attack walkthrough

1. The caller requests 250e6, scaled to 250e18 USD.
2. COLL is worth 1000e18, so the partial-sell branch runs.
3. `amountToSellUnits` evaluates to 0. The router is called with 0.
4. No COLL moves. DAI raised is 0. The fair size computed alongside is 250e18.

The control, on the same balances, sells 250e18 COLL, leaves 750e18 COLL, and holds 250e18 DAI.

## Diagrams

```mermaid
flowchart TD
    A["Need 250e18 USD from 1000e18 COLL"] --> B["Partial-sell branch, pathsell is set"]
    B --> C["VULN: ratio is divided by 1e18"]
    C --> D["amountToSellUnits truncates to 0"]
    D --> E["Router is called with 0"]
    E --> F["0 COLL sold and 0 DAI raised, not 250e18"]
```

## Impact

The peg-down sell moves none of the collateral it meant to sell. Here that is a 250e18 COLL shortfall and 250e18 DAI that is never raised, so the USSD buy that follows this leg has nothing to spend. The treasury keeps the full 1000e18 COLL.

## Remediation

Sell `balance * amountToBuyLeftUSD / collateralval`. Do not divide the USD ratio by 1e18 before multiplying by the token balance.

## Fix

**Size the partial collateral sell as balance * amountToBuyLeftUSD / collateralval.** The audited
branch of `BuyUSSDSellCollateral` multiplies the collateral balance by `amountToBuyLeftUSD` before
dividing by `collateralval`, and drops both extra `/ 1e18` divisions. That is the only change: the
assignment keeps its two lines, and the storage layout, the interface and the `corrected` control
branch are as before.

```diff
                     } else {
-                        // @> VULN: the ratio is divided by 1e18 before scaling by balance, so it truncates to 0.
-                        amountToSellUnits = IERC20Upgradeable(collateral[i].token).balanceOf(USSD)
-                            * ((amountToBuyLeftUSD * 1e18 / collateralval) / 1e18) / 1e18;
+                        // FIX: both USD values are 18-decimal, so scale the balance by their ratio, multiply first.
+                        amountToSellUnits = IERC20Upgradeable(collateral[i].token).balanceOf(USSD) * amountToBuyLeftUSD
+                            / collateralval;
                     }
```

**Why it stops the exploit.** The harm is the zero-size sell: in the partial-sell branch the USD
ratio is below 1, so dividing it by 1e18 before applying the balance truncates it to 0. With the
fix the expression is `1000e18 * 250e18 / 1000e18 = 250e18`: the swap moves 250e18 COLL and the
treasury receives 250e18 DAI. The run's check that the sell was 0 (`require(sold == 0)`) reverts
with `buggy sold` and the whole run is rolled back. Replaying the same peg-down call on the same
state sells 250e18 COLL, raises 250e18 DAI and leaves 750e18 COLL.

**Provenance.** The Sherlock report ([issue 535](https://github.com/sherlock-audit/2023-05-USSD-judging/issues/535))
reduces the intended size to `balance * amountToBuyLeftUSD / collateralval` and recommends deleting
the superfluous 1e18 factor. The issue thread links no sponsor fix, and the `main` branch of
[USSDofficial/ussd-contracts](https://github.com/USSDofficial/ussd-contracts/blob/main/contracts/USSDRebalancer.sol)
still carries the original expression after its post-audit commits, so there is no shipped fix to
copy. Deleting only the trailing `/ 1e18` would still leave
`(amountToBuyLeftUSD * 1e18 / collateralval) / 1e18`, which is 0 in this branch, so the patch
implements the report's reduced formula instead, multiplying before dividing.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl.sol](patch/src/test/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl.sol);
[test/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl_patch.sol](test/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sells_zero_instead_of_250e18` (control, original code) | PASS: sold 0, fair 250e18, 0 DAI raised, 1000e18 COLL untouched |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy sold`; the same call then sells 250e18 COLL, raises 250e18 DAI, leaves 750e18 COLL |
| `test_patched_partialSellScalesWithRequest` (functionality) | PASS: requests of 1e6, 100e6, 333333333 and 999999999 sell the matching USD fraction of the balance, identical to the corrected reference branch |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed rebalancer. "Go to the fix" stops on the assignment that now sizes the
sell at 250e18.

## How to reproduce

```bash
cd 19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl_exp
forge test -vv
```

The exploit test asserts sold units 0 and fair units 250e18. The control test asserts 250e18 COLL sold and 250e18 DAI raised.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl.md
- Sherlock judging: https://github.com/sherlock-audit/2023-05-USSD-judging/issues/535
- Contest report: https://github.com/sherlock-audit/2023-05-USSD-judging
- Audited rebalancer: https://github.com/sherlock-audit/2023-05-USSD/blob/6d7a9fdfb1f1ed838632c25b6e1b01748d0bafda/ussd-contracts/contracts/USSDRebalancer.sol#L121
