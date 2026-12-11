# Zaros: ADL start pays a trader 0 of a 100 USD profit and the market keeps it

> **Vulnerability classes:** `vuln/logic/wrong-condition` · `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 USD of trader PnL. The payout is 0 and the market keeps the 100 |
| **Vulnerable contract** | `Market.settle` applying `getAutoDeleverageFactor` |
| **Attacker EOA** | `0x000000000000000000000000000000000000c33a` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | ADL factor is x^z, so it is 0 at the start threshold and 1 at the end |

## TL;DR

`getAutoDeleverageFactor` sets the factor to `x^z`, where `x` is 0 when the debt ratio equals the ADL start threshold and 1 when it equals the end threshold. Settlement multiplies a positive PnL by that factor. At the moment ADL turns on, a 100 USD profit is paid as 0 and stays in the market. The control uses `(1 - x)^z`, which is 1 at the start, and pays the trader the full 100 USD.

## Background

CodeHawks contest `2025-01-zaros-part-2`, finding by 0xtimefliez. The factor is applied in `getAdjustedProfitForMarketId` and then credited in `SettlementBranch` when the trader's PnL is positive. The report's example is a factor of 0 at the start threshold and 1 at the end threshold, so traders receive none of their PnL when the market first enters ADL.

## The vulnerable code

```solidity
UD60x18 unscaledDeleverageFactor = Math.min(marketDebtRatio, autoDeleverageEndThresholdX18).sub(
    autoDeleverageStartThresholdX18
).div(autoDeleverageEndThresholdX18.sub(autoDeleverageStartThresholdX18));

autoDeleverageFactorX18 = unscaledDeleverageFactor.pow(autoDeleverageExponentZX18);
```

viaIR inlines `pow` for exponent 1, so the executed payout is the next line. The stored factor is still the result of that formula:

```solidity
lastFactor = UD60x18.unwrap(factor);
// @> VULN: x^z is 0 at the ADL start threshold, so the trader's profit is multiplied by zero
payout = pnl * lastFactor / 1e18;
```

The recommended change from the report is `UD60x18_UNIT.sub(unscaledDeleverageFactor).pow(...)`.

## Root cause

The curve is increasing in the debt ratio. ADL is defined to start cutting profits at the start threshold and to cut them fully at the end threshold. This implementation does the opposite: a ratio equal to the start yields 0, and a ratio equal to the end yields 1.

## Preconditions

- Delegated credit is 1,000 USD and debt is 500 USD, so the debt ratio is 0.5.
- The start threshold is 0.5, the end threshold is 0.8, and the exponent is 1.
- ADL is triggered because the ratio is greater than or equal to the start.
- The trader's positive PnL is 100 USD, held where settlement can pull it.

## Attack walkthrough

1. Settlement runs while the ratio equals the start threshold. ADL is on.
2. The unscaled factor is `(0.5 - 0.5) / (0.8 - 0.5) = 0`. Raised to exponent 1 it is still 0.
3. The payout is `100 * 0`. The trader is paid nothing.
4. The market pulls the 100 USD and keeps all of it.
5. The stored factor is 0 and the trader balance is 0.
6. The control computes `(1 - 0)^1 = 1`, pays the trader 100 USD, and leaves the market empty.

## Diagrams

```mermaid
flowchart TD
    A["Debt ratio equals the ADL start threshold of 0.5"] --> B["ADL is triggered"]
    B --> C["Unscaled factor x is 0"]
    C --> D["VULN multiplies the 100 USD profit by x^z"]
    D --> E["Payout is 0 and the market keeps 100 USD"]
    C --> F["Control uses 1 minus x"]
    F --> G["Control pays the trader the full 100 USD"]
```

## Impact

A trader with 100 USD of positive PnL receives 0 at the start of ADL. The 100 USD stays in the market. The same formula would pay the full profit at the end threshold, which is the inversion the report describes. The control pays the trader 100 USD.

## Remediation

Set the factor to `(1 - unscaledDeleverageFactor) ^ exponent`, which is the diff in the CodeHawks report. At the start threshold the factor is then 1 and the trader is paid in full. It falls toward 0 only as the ratio approaches the end threshold.

## Fix

**Raise (1 - x) to the power, not x, in the ADL factor.** `getAutoDeleverageFactor` now
returns `(1 - unscaledDeleverageFactor)^z` instead of `unscaledDeleverageFactor^z`. That one
expression is the only code change (two comments are updated); the storage layout, the interface
and the trigger check are as before.

```diff
-        // x^z is 0 when the debt ratio equals the start threshold. viaIR inlines pow.
-        autoDeleverageFactorX18 = unscaledDeleverageFactor.pow(autoDeleverageExponentZX18);
+        // FIX: (1 - x)^z is 1 at the start threshold and 0 at the end threshold. viaIR inlines pow.
+        autoDeleverageFactorX18 = UD60x18.wrap(UD60x18_UNIT).sub(unscaledDeleverageFactor).pow(autoDeleverageExponentZX18);
     }
 
     function settle(address trader) external returns (uint256 payout) {
         ...
         UD60x18 factor = getAutoDeleverageFactor(credit, totalDebt);
         lastFactor = UD60x18.unwrap(factor);
-        // @> VULN: x^z is 0 at the ADL start threshold, so the trader's profit is multiplied by zero
+        // The factor is now 1 at the ADL start threshold, so the trader's profit is paid in full
         payout = pnl * lastFactor / 1e18;
```

**Why it stops the exploit.** The harm is the zero payout at a debt ratio of 0.5, the ADL start
threshold. With the fix `x = (0.5 - 0.5) / (0.8 - 0.5) = 0` gives a factor of `(1 - 0)^1 = 1`, so
`settle` pays the trader the full 100 USD and keeps 0. The run's check that the stored factor is 0
(`require(market.lastFactor() == 0)`) reverts with `factor` and the whole run is rolled back: the
market holds 0 USD. The factor now falls as the debt ratio rises: 1 at 0.5, 0.5 at 0.65, 0 at the
0.8 end threshold and beyond.

**Provenance.** The CodeHawks finding's recommendation:
`UD60x18_UNIT.sub(unscaledDeleverageFactor).pow(autoDeleverageExponentZX18)`. No public Zaros fix
commit was found; the contest repository
[Cyfrin/2025-01-zaros-part-2](https://github.com/Cyfrin/2025-01-zaros-part-2/blob/main/src/market-making/leaves/Market.sol)
still has the `x^z` line. In this PoC `UD60x18_UNIT` is a plain `uint256` constant, so the patch
wraps it with `UD60x18.wrap`, the same expression the PoC's `MarketFixed` control uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git.sol](patch/src/test/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git.sol);
[test/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git_patch.sol](test/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_adl_start_pays_trader_zero` (control, original code) | PASS: factor 0, trader paid 0, market keeps 100 USD |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `factor`; market holds 0 USD; the same settlement on a patched market pays the trader 100 USD with factor 1e18 |
| `test_patched_factorFallsAcrossAdlRange` (functionality) | PASS: factor 1 at ratio 0.5, 0.5 at 0.65, 0.2 at 0.74, 0 at 0.8 and 0.9, 1 when debt ≥ credit |
| `test_patched_settleMidwayPaysHalf` (functionality) | PASS: at ratio 0.65 the trader is paid 50 USD and the market keeps 50 USD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed market. "Go to the fix" stops on the payout line, where the profit is
now multiplied by a factor of 1.

## How to reproduce

```bash
cd 49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git_exp
forge test -vv
```

`test_exploit_adl_start_pays_trader_zero` asserts factor 0, trader balance 0, and 100 USD left in the market. `test_control_one_minus_x_pays_full_pnl` asserts factor 1, the trader receives 100 USD, and the market is empty. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git.md
- CodeHawks submission: https://codehawks.cyfrin.io/c/2025-01-zaros-part-2/s/797
- Blamed function: https://github.com/Cyfrin/2025-01-zaros-part-2/blob/main/src/market-making/leaves/Market.sol#L174
