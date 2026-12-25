# Position Exchange — the order book refunds a filled buy left marked resting across a bitmap word boundary

> **Vulnerability classes:** vuln/logic/missing-fill-flag · vuln/defi/order-book-double-refund · vuln/arithmetic/bitmap-word-boundary
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,771,335 and `[PASS] testExploit` plus `[PASS] testControl_NoCancelRefundNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **779.791553125880659854 BUSD** — all of it — drained from the USDT/BUSD PairManager (it was left with 0.000024 BUSD). The attacker kept **701.589139942358330284 BUSD** plus 4.825362 USDT; the rest was the 0.2% order-book fee and a 69.38 USDT residue another address took 23 minutes later. The seedless Playground nets the same 701.589139942358330284 BUSD. |
| **Vulnerable contract** | PairManager implementation [`0x46b0dd60f66b4ece9458aa7088153928ec6d3327`](https://bscscan.com/address/0x46b0dd60f66b4ece9458aa7088153928ec6d3327#code) (behind proxy `0x18da82E287Dc9F684E437c55448F2AF9EEED29d7`), via the SpotHouse entry point [`0xFC7272905E92f00e90cF3DF0b6F95A25230bd86C`](https://bscscan.com/address/0xfc7272905e92f00e90cf3df0b6f95a25230bd86c) |
| **Victim** | USDT/BUSD PairManager and the traders whose BUSD it custodied |
| **Attack tx** | [`0xb3eb91a99caedae2b3291d3706353c0fd11348b9b1192a808bca668311a6e1dc`](https://bscscan.com/tx/0xb3eb91a99caedae2b3291d3706353c0fd11348b9b1192a808bca668311a6e1dc) |
| **Chain / block / date** | BNB Chain / fork block **139,771,335** (one block before the attack tx) / 2026-12-16 |

## TL;DR

Position Exchange's spot order book is price-time: each price step (pip) holds a queue of resting orders, and a liquidity bitmap keeps one bit per pip, 256 pips to a word, saying "this pip has resting orders." When a taker eats a pip in full, the pip's orders must be flagged filled and its bit cleared.

The matching loop (`MatchingEngineCore`) has three branches per pip. The partial-fill branch calls `partiallyFill`; the exact-fill branch calls `tickPosition[pip].fullFillLiquidity()` and clears the bit. The middle branch — the pip is consumed **whole** and the taker keeps going — advances past the pip with `moveForward1Pip` but **never calls `fullFillLiquidity()`**. The orders at a pip consumed whole therefore keep `isFilled = false` and their full size. The pips swept this way are supposed to be cleared afterwards in bulk by `LiquidityBitmap.unsetBitsRange(startPip, endPip)`, but that routine masks a single 256-pip word, so when the swept range crosses a word boundary downward it clears the bit in the upper word and leaves the matching pip's bit in the lower word set.

So a resting buy taken in full can be left reading as pending **and** marked as still having liquidity. `cancelAllLimitOrder()` walks the trader's stored orders and refunds any that are not filled — so it pays the taken buy's BUSD out a second time, out of the BUSD the PairManager custodied for everyone else.

The attacker is on both sides of its own pair. With the price parked at pip 1,126,401 (word 4,400 begins at pip 1,126,400):

1. buy 69.3839 USDT at pip **1,126,399** — the last pip of word 4,399 — paying 781.54 BUSD into the PairManager;
2. buy 0.001 USDT at pip **1,126,400** — the first pip of word 4,400;
3. sell 69.3859 USDT at pip 1,126,398, 0.001 more than the two buys: it takes both buys whole and is paid 779.99 BUSD (781.55 less the 0.2% fee), and the sweep across the word boundary leaves the buy at 1,126,399 reading as resting and unfilled;
4. `cancelAllLimitOrder()` refunds that buy's full 781.54 BUSD a second time.

Reproduction: one flash-loaned round trip drains all **779.79 BUSD** the PairManager held and the attacker keeps **701.59 BUSD** + 4.83 USDT. The same order-book sequence with the final `cancelAllLimitOrder()` removed only pays fees and loses 75.13 USDT — so the double refund of the filled order is the entire source of the gain.

## The call

`MatchingEngineCore`'s per-pip matching loop. The exact-fill branch marks the pip filled; the branch that consumes a pip whole does not:

```solidity
if (liquidity > remainingQuantity) {
    // pip partially filled and stop here
    tickPosition[step.pipNext].partiallyFill(remainingQuantity.Uint256ToUint128());
    state.updateTradedSize(remainingQuantity, step.pipNext, true);
    ...
} else if (remainingQuantity > liquidity) {
    // order in that pip will be fulfilled
    state.updateTradedSize(liquidity, step.pipNext, false);     // @> traded size only
    state.moveForward1Pip(step.pipNext);                        // @> no fullFillLiquidity(), no bit toggle
} else {
    // remaining size = liquidity
    liquidityBitmap.toggleSingleBit(step.pipNext, false);
    state.updateTradedSize(liquidity, step.pipNext, true);
    tickPosition[step.pipNext].fullFillLiquidity();             // <- the fill flag the middle branch omits
}
```

The pips the middle branch walks over are meant to be cleared in one shot afterwards by `LiquidityBitmap.unsetBitsRange(state.startPip, ...)`, which masks a single word and reaches into the previous word only through one `if (fromBitPos == 0) toggleSingleBit(_fromPip - 1, false)` special case. Across a 256-pip word boundary the matching pip in the lower word is left set. Either way the order's own `isFilled` flag, which `cancelAllLimitOrder` reads, was never set.

After the sell the PoC asserts the bug directly: `hasLiquidity(1,126,400) == false`, `hasLiquidity(1,126,399) == true`, and `getPendingOrderDetail(1,126,399, 1)` returns `isFilled = false, size = 69.3839e18, partialFilled = 0` — a fully-taken order still reading as untouched.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Moolah
    participant K as Pancake
    participant S as SpotHouse
    participant P as PairManager
    A->>M: flash loan 1200 USDT no fee
    A->>K: swap 800 USDT to BUSD
    A->>S: buy at pip 1126399 and 1126400
    A->>S: sell across the word boundary
    S->>P: take both buys, bit and fill flag left stale
    A->>S: cancelAllLimitOrder
    S->>P: refund the already filled buy again
    A->>K: swap BUSD to repay
    A->>M: repay flash loan
```

## Fix

**Flag the orders at a pip consumed whole as filled, the same way the exact-fill branch does.** The one-point change adds the `fullFillLiquidity()` call the middle branch is missing, so a resting order taken in full can never read as pending again.

```diff
     } else if (remainingQuantity > liquidity) {
         // order in that pip will be fulfilled
         state.updateTradedSize(liquidity, step.pipNext, false);
+        tickPosition[step.pipNext].fullFillLiquidity();
         state.moveForward1Pip(step.pipNext);
     } else {
```

**Why it stops the exploit.** The drain needs the buy at pip 1,126,399 to still read as resting after the sell took it, so that `cancelAllLimitOrder()` refunds its 781.54 BUSD a second time. With `fullFillLiquidity()` applied when the pip is consumed whole, `getPendingOrderDetail(1,126,399, 1)` returns `isFilled = true` and the cancel refunds nothing. The round trip is then just a buy and a sell that pay the 0.2% fee — a loss, exactly like the negative-control test. The fix is local to the one branch; the partial-fill and exact-fill branches are unchanged.

A complementary hardening is to make `LiquidityBitmap.unsetBitsRange` clear both words when the swept range straddles a 256-pip boundary (today it relies on a single `fromBitPos == 0` special case), so a swept pip never keeps its bit after the price has crossed it. Marking the fill is the smaller change and the one that closes the refund path `cancelAllLimitOrder` actually walks.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133556068785717506). The PairManager / MatchingEngine source is verified on BscScan (solc 0.8.2); no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-PositionExchange_exp -vv
```

`testExploit` asserts the attacker drains all 779.79 BUSD the PairManager held and keeps 701.589139942358330284 BUSD + 4.825362 USDT. `testControl_NoCancelRefundNoProfit` runs the same order-book sequence without the final `cancelAllLimitOrder()` and asserts it loses money (−75.13 USDT), isolating the double refund of the filled order as the sole source of profit.
