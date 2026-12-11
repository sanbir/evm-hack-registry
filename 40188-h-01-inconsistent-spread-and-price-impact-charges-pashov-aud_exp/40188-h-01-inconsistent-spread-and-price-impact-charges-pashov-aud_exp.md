# Gains Network gTrade: pre-v9.2 trades escape half their spread and price-impact charges

> **Vulnerability classes:** vuln/fee-theft · vuln/logic · vuln/accounting
>
> **Reproduction:** a faithful minimal reproduction of the finding — the increase-side `prepareCallbackValues` price-impact call and the close-side `getTradeClosingPriceImpact` early return are reproduced **verbatim** (the vulnerable line marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-July2.md -->

## Root cause

The protocol splits the spread + price-impact charge in half between the position-size *increase* and the *close*. But the increase path charges half **unconditionally**, while the close path charges **zero** for any trade opened before v9.2 — so a pre-v9.2 trade that increases and then closes pays only 50% of what it owes. The vulnerable increase-side call, reproduced verbatim:

```solidity
    function prepareCallbackValues(
        ITradingStorage.Trade memory _existingTrade,
        ITradingStorage.Trade memory _partialTrade,
        ITradingCallbacks.AggregatorAnswer memory _answer
    ) internal view returns (IUpdatePositionSizeUtils.IncreasePositionSizeValues memory values) {
        ...
        // 3. Calculate price impact values
        (, values.priceAfterImpact) = _getMultiCollatDiamond().getTradePriceImpact(
@>          TradingCommonUtils.getMarketExecutionPrice(_answer.price, _answer.spreadP, _existingTrade.long, true), // @audit charge half of spread and price impact regardless of trade opened before or after v9.2
            _existingTrade.pairIndex,
            _existingTrade.long,
            _getMultiCollatDiamond().getUsdNormalizedValue(
                _existingTrade.collateralIndex,
                values.positionSizeCollateralDelta
            ),
            false,
            true,
            0
        );
        ...
    }
```

The `true` in `getMarketExecutionPrice(..., /*useHalfSpread*/ true)` halves the charge on every increase. Meanwhile `getTradeClosingPriceImpact` returns the raw market price (zero charge) whenever `maxLiqSpreadP == 0`, the flag that marks a pre-v9.2 trade — so the "other half" that a post-v9.2 trade pays on close is never collected from a pre-v9.2 trade.

## Why it's exploitable here

Following the finding with concrete numbers (1,000 DAI collateral, 10x leverage → 10,000 DAI notional, 1% combined spread + price impact, price $1,000 at `P_10`):

1. A trade opened before v9.2 has `maxLiqSpreadP == 0`.
2. The trader **increases** the position. `getMarketExecutionPrice(..., true)` applies half the 1% → execution price `1005e10`, and the real charge pulled is `10000e18 * 5e10 / 1000e10 = 50e18` (50 DAI).
3. The trader **closes**. `getTradeClosingPriceImpact` hits the `maxLiqSpreadP == 0` early return and charges `0`.
4. Total paid: 50 DAI. The correct full charge for a pre-v9.2 trade is `100e18` (100 DAI). The protocol under-collects **50 DAI — 50%** of the spread + price impact it was owed. An identical **post-v9.2** trade's close *does* collect that other 50 DAI, proving the shortfall is real and version-specific.

## Attack path

```mermaid
flowchart TD
  S0["Trade carries its collateral"]
  S1["Mark the trade pre-v9.2"]
  S2["Increase charges only half spread"]
  S3["Close path skips pre-v9.2 charge"]
  S4["Only 50e18 actually collected"]
  H["Protocol under-collects 50e18 — half the spread never paid"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b…`:

1. **L57** — Trade carries its collateral: Setup: the Trade struct's collateralAmount field holds the position margin; with leverage it sets the notional the spread and price impact are charged on.
2. **L203** — Mark the trade pre-v9.2: Setup: setLiquidationParams sets maxLiqSpreadP = 0 for this position, the exact flag the code treats as 'trade opened before v9.2'.
3. **L252** — Increase charges only half spread: Root cause: prepareCallbackValues passes useHalfSpread=true unconditionally, so an increase charges only 50% spread+price-impact, even for a pre-v9.2 trade.
4. **L272** — Close path skips pre-v9.2 charge: getTradeClosingPriceImpact runs on close and, when maxLiqSpreadP == 0, returns the raw market price, so a pre-v9.2 trade pays zero closing spread.
5. **L303** — Only 50e18 actually collected: increasePositionSize converts the half-spread execution price into the real charge of 50e18, half of the 100e18 the position truly owes.
6. **L332** — Uncollected half recorded at sink: An identical post-v9.2 trade's close collects the other 50e18; the pre-v9.2 trade escapes it, so that 50e18 shortfall is minted to the sink as harm.
7. **L347** — Market price fixed at $1000: Setup: MARKET_PRICE = 1000e10 pins the $1000 execution price (P_10 precision) used for the increase and the close throughout the run.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **a pre-v9.2 trade increases paying only 50e18, closes paying 0, and the 50e18 the protocol fails to collect (the other half a post-v9.2 trade would pay) is recorded at the sink**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Charge the full spread on a position increase for trades opened before v9.2.** In
`prepareCallbackValues` the `useHalfSpread` argument of `getMarketExecutionPrice` is no longer a
hard-coded `true`: it is `true` only when the trade was opened after v9.2 (`maxLiqSpreadP != 0`).
That is the only change: the close path, the storage layout and the interface are as before.

```diff
         (, values.priceAfterImpact) = _getMultiCollatDiamond().getTradePriceImpact(
-            TradingCommonUtils.getMarketExecutionPrice(_answer.price, _answer.spreadP, _existingTrade.long, true), // @> VULN: charges HALF ("true") spread+price-impact on a position-size INCREASE regardless of version; a pre-v9.2 trade (whose close charges 0) must be charged the FULL 100% here
+            TradingCommonUtils.getMarketExecutionPrice(_answer.price, _answer.spreadP, _existingTrade.long, _getMultiCollatDiamond().getTradeLiquidationParams(_existingTrade.user, _existingTrade.index).maxLiqSpreadP != 0), // FIX: half spread+price-impact only for a trade opened after v9.2 (its close pays the other half); a pre-v9.2 trade (close charges 0) pays the full 100% here
             _existingTrade.pairIndex,
             _existingTrade.long,
```

**Why it stops the exploit.** The shortfall comes from a pre-v9.2 trade paying half on the
increase and nothing on the close. With the fix the increase of the pre-v9.2 trade
(`maxLiqSpreadP == 0`) is priced at `1010e10` instead of `1005e10`, so it is charged the full
`100e18` on the 10,000e18 position; the close still charges `0`, which is now correct because the
whole charge was paid on the increase. The run's check that the increase charged only half
(`require(increaseCharged == 50e18, ...)`) reverts with `increase must charge only HALF (bug)`, the
run is rolled back and no uncollected spread is marked to the sink. A post-v9.2 trade still pays
`50e18` on the increase and `50e18` on the close, the same `100e18` in total.

**Provenance.** Pashov's recommendation for H-01 is to charge 100% spread and price impact on a
position increase when the trade was opened before v9.2. Gains Network shipped that rule in the
[v9.2.1 update](https://docs.gains.trade/developer/technical-reference/contracts/changelogs/v9.2.1-update):
`getMarketExecutionPrice` gained `_open` / `_contractsVersion` arguments and halves the spread only
when the trade's `contractsVersion` is v9.2 or later, so pre-v9.2 trades keep paying 100% spread
when adding to a position and nothing on close. The gTrade contracts repository (including the
fix-review commit `60cd9dd` named in the report) is not public, so the change is taken from the
published changelog. This PoC has no `contractsVersion` field; it marks a pre-v9.2 trade with
`maxLiqSpreadP == 0`, the same test the audited `getTradeClosingPriceImpact` uses, so the patch
derives the half-spread flag from that value at the vulnerable call.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud.sol](patch/src/test/40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud.sol);
[test/40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud_patch.sol](test/40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_preV92_avoids_full_spread_charge` (control, original code) | PASS: pre-v9.2 increase charged 50e18, close 0, full charge 100e18, 50e18 uncollected marked to the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `increase must charge only HALF (bug)`; 0 marked to the sink; the same pre-v9.2 increase + close collects 100e18 + 0 |
| `test_patched_postV92TradePaysHalfOnIncreaseAndClose` (functionality) | PASS: a post-v9.2 trade pays 50e18 on the increase and 50e18 on the close, 100e18 in total |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the `getMarketExecutionPrice` call
that now reads the trade's `maxLiqSpreadP` instead of always halving the spread.
