# Cove: stale basket USD value passes an over-deviated rebalance

> **Vulnerability classes:** vuln/logic · vuln/accounting · vuln/fee-calculation
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the rebalance call sequence, the internal-trade fee block, and the deviation check of `BasketManagerUtils` are reproduced **verbatim** (the vulnerable omission marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Cove-security-review_2024-12-30.md -->

## Root cause

In Cove's `BasketManagerUtils` rebalance library, `totalValues` — the per-basket USD value — is populated by `_initializeBasketData` and then handed to both `_validateExternalTrades` and `_isTargetWeightMet`. But `_processInternalTrades`, which charges a swap fee that lowers each basket's real USD value, is called **without** the `totalValues` array and never decrements it, so the later deviation check divides post-fee balances by a stale, too-high denominator. The vulnerable call order, reproduced verbatim:

```solidity
uint256[] memory totalValues = new uint256[](numBaskets);
// 2d array of asset balances for each basket
uint256[][] memory basketBalances = new uint256[][](numBaskets);
_initializeBasketData(self, baskets, basketAssets, basketBalances, totalValues);
// NOTE: for rebalance retries the internal trades must be updated as well
@>  _processInternalTrades(self, internalTrades, baskets, basketBalances);
_validateExternalTrades(self, externalTrades, baskets, totalValues, basketBalances);
if (!_isTargetWeightMet(self, baskets, basketTargetWeights, basketAssets, basketBalances, totalValues)) {
         revert TargetWeightsNotMet();
}
```

`_validateExternalTrades` and `_isTargetWeightMet` both receive `totalValues`; only `_processInternalTrades` is called without it — yet it is the one leg that actually reduces the baskets' USD value by charging swap fees. The array is therefore out of sync exactly where the deviation math relies on it.

## Why it's exploitable here

Following a concrete rebalance with assets priced at $1 and `swapFee = 100` (0.5% per leg). `fromBasket` holds A=5500, B=3000, C=1500 ($10,000), with target weights A 50% / B 25% / C 25%. The internal trade sells 1000 B and buys 1000 C:

1. `_initializeBasketData` records `totalValues = $10,000`.
2. `_processInternalTrades` charges `feeOnSell = 1000*100/20000 = 5 B` and `feeOnBuy = 5 C` ($10 total). `fromBasket` ends A=5500, B=2000, C=2495 — real value **$9,995**.
3. `_isTargetWeightMet` divides by the **stale $10,000**: A's weight = 5500/10000 = 55.0%, whose 5.0% gap from the 50% target is not greater than the 5% bound → the rebalance **passes**.
4. With the fee-corrected **$9,995** denominator, A's weight = 5500/9995 = 55.03%, a 5.03% gap that **exceeds** `_MAX_WEIGHT_DEVIATION` → the same trade should be **rejected**.

Identical post-trade balances, opposite verdicts — the only difference is the denominator. The stale check silently accepts a rebalance that breaches the deviation guard; the $10 of swap fees that `totalValues` never subtracted is recorded at the SINK as the quantified accounting drift.

## Attack path

```mermaid
flowchart TD
  S0["Weight-deviation diff helper"]
  S1["Internal trades skim swap fees"]
  S2["Buy-leg swap fee charged"]
  S3["In-memory balances reflect fees"]
  S4["Deviation check divides by totalValue"]
  H["Stale denominator accepts an over-deviated rebalance — $10 fee drift unaccounted"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4…`:

1. **L50** — Weight-deviation diff helper: Setup: MathUtils.diff returns the absolute gap between a basket's target weight and its measured after-trade weight, compared against _MAX_WEIGHT_DEVIATION.
2. **L180** — Internal trades skim swap fees: _processInternalTrades settles the trade against the real ledger and skims swap fees into collectedSwapFees, lowering both baskets' actual USD value.
3. **L199** — Buy-leg swap fee charged: The verbatim fee block charges feeOnBuy = 1000*100/20000 = 5 C and emits SwapFeeCharged, so fromBasket receives only 995 C, not the full 1000.
4. **L214** — In-memory balances reflect fees: basketBalances credits fromBasket only buyAmount minus feeOnBuy (995 C), so the later deviation check sees true post-fee holdings.
5. **L228** — Deviation check divides by totalValue: _isTargetWeightMet divides each asset's post-fee USD value by the totalValue its caller passes; its correctness rests entirely on that denominator.
6. **L264** — totalValues omitted from trades: Root cause: _processInternalTrades is called without the totalValues array and never subtracts the fees it charges, so a stale, too-high denominator is reused.
7. **L283** — Funded basket rebalanced: Setup: FROM_BASKET holds $10,000 (A=5500, B=3000, C=1500); after the fee-charging trade its true value is $9,995 while totalValues still reads $10,000.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **the stale-denominator deviation check accepts a rebalance whose fee-corrected weights breach `_MAX_WEIGHT_DEVIATION`, and the $10 of unaccounted swap fees is minted to the SINK**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Subtract the internal-trade swap fees from the basket's total USD value.** `_processInternalTrades`
now takes the basket's `totalValue`, subtracts the USD value of the swap fee it charges, and hands
the adjusted total back to `proposeRebalance`, whose deviation check then uses it. No state variable,
event or external function changes. This is the fix Cove shipped for this finding
([commit c394cfc, "fix(PASHOV-H01): decrease the total values when fees are taken out on internal trades"](https://github.com/Storm-Labs-Inc/cove-contracts-core/commit/c394cfc44acf9a37313548e68831694640e44275)).

```diff
-    function _processInternalTrades(InternalTrade memory trade, uint256[] memory basketBalances)
+    function _processInternalTrades(InternalTrade memory trade, uint256[] memory basketBalances, uint256 totalValue)
         internal
-        returns (uint256 totalFees, uint256 fromBasketDrift)
+        returns (uint256 totalFees, uint256 fromBasketDrift, uint256 newTotalValue)
     {
         Info memory info;
         uint256 initialBuyAmount = trade.buyAmount;
 
         if (swapFee > 0) {
             info.feeOnSell = FixedPointMathLib.fullMulDiv(trade.sellAmount, swapFee, 20_000);
+            uint256 sellValue = FixedPointMathLib.fullMulDiv(trade.sellAmount, price[trade.sellToken], 1e18);
+            uint256 feeValue = FixedPointMathLib.fullMulDiv(sellValue, swapFee, 20_000);
+            totalValue -= feeValue; // FIX: the fee's USD value leaves the basket's total value
             collectedSwapFees[trade.sellToken] += info.feeOnSell;
             emit SwapFeeCharged(trade.sellToken, info.feeOnSell);
         }
@@
         fromBasketDrift = FixedPointMathLib.fullMulDiv(info.feeOnBuy, price[trade.buyToken], 1e18);
+        newTotalValue = totalValue; // FIX: hand the fee-adjusted total back to the caller
     }
@@
         // NOTE: for rebalance retries the internal trades must be updated as well
-        (totalFees, basketDrift) = _processInternalTrades(trade, basketBalances); // @> VULN: totalValues is NOT passed/updated here — the swap fees charged inside lower the basket's USD value, but the stale `totalValue` denominator is reused by _isTargetWeightMet below
+        (totalFees, basketDrift, totalValue) = _processInternalTrades(trade, basketBalances, totalValue); // FIX: totalValues is passed in and the swap fees are subtracted from it
         _validateExternalTrades();
 
-        // Vulnerable check: divides post-fee balances by the STALE totalValue.
+        // The deviation check now divides post-fee balances by the fee-adjusted totalValue.
         metStale = _isTargetWeightMet(basketBalances, totalValue);
-        // Corrected check: same balances, denominator reduced by the fees charged.
-        metCorrected = _isTargetWeightMet(basketBalances, totalValue - basketDrift);
+        // totalValue is already fee-adjusted, so the "corrected" check is the same check.
+        metCorrected = _isTargetWeightMet(basketBalances, totalValue);
```

**Why it stops the exploit.** The rebalance only passed because `_isTargetWeightMet` divided
fromBasket's post-fee holdings (A=5500, B=2000, C=2495) by the pre-fee $10,000, putting asset A
exactly on the 5% bound (55.00%). With the fee's $5 taken out, the denominator is $9,995, A's weight
is 55.03%, 5.03% off its 50% target, and `proposeRebalance` reverts with `TargetWeightsNotMet()`.
The revert unwinds the trade and both fees, and the PoC never reaches its DRIFT mint: the SINK keeps 0
instead of the 10 DRIFT of the vulnerable run. Rebalances whose fee-adjusted weights are within the
bound still go through.

**Provenance.** Cove's commit passes the `totalValues` array into `_processInternalTrades` and,
inside the fee block, subtracts `feeValue = sellValue * swapFee / 20_000` from both the from- and
the to-basket's entry. This reproduction tracks and checks only fromBasket's total, as a scalar, so the
patch applies the fromBasket half and returns the adjusted scalar instead of mutating an array. The
PoC also computes a side-by-side "fee-corrected" check (`totalValue - basketDrift`); with the
denominator already adjusted that would subtract the fee twice, so it now reuses the adjusted total.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results.sol](patch/src/test/57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results.sol);
[test/57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results_patch.sol](test/57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results_patch.sol)
runs the same `Exploit` against it.

```bash
cd 57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_staleTotalValues_acceptsInvalidRebalance` (control, original code) | PASS: stale check reports met, fee-corrected check not met, 10 DRIFT at the SINK |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `TargetWeightsNotMet()`; ledger untouched (fromBasket B 3000, C 1500), no fees collected, SINK holds 0 DRIFT |
| `test_patched_inBoundsRebalanceStillAccepted` (functionality) | PASS: A=5000/B=3500/C=1500 basket, same trade accepted; 5 B + 5 C fees collected, fromBasket ends B 2500, C 2495 |
| `test_patched_noFeeBoundaryStillAccepted` (functionality) | PASS: with `swapFee = 0` the PoC's balances (A exactly on the 5% bound) are still accepted, full 1000 C received |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line that takes the fee's value
out of `totalValue`.
