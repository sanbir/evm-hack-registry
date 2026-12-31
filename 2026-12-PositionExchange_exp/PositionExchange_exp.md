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

**Clear the lowest swept pip in `unsetBitsRange` when it is the last bit of the previous bitmap word.** In the deployed PairManager a pip consumed whole is marked filled only by clearing its bit: the matching loop leaves the pip's orders alone, `LiquidityBitmap.unsetBitsRange(first, last)` clears the swept range afterwards, and `getPendingOrderDetail` reports `isFilled = true` for every order at a pip whose bit is clear. The routine shifts both ends of the range up by one before it masks. When the lowest pip is `256 * n - 1`, its shifted position is bit 0 of word `n`, so the mask starts in word `n` and the pip's own bit (bit 255 of word `n - 1`) stays set. The fix clears that pip on its own and lets the existing masks handle the rest of the range. Storage layout, interface and the matching loop are unchanged.

```diff
         (uint128 fromMapIndex, uint8 fromBitPos) = position(fromPip);
         (uint128 toMapIndex, uint8 toBitPos) = position(toPip);
+        if (fromBitPos == 0) {
+            // both ends were shifted up by one, so the lowest pip of the range is
+            // bit 255 of the previous word: clear it on its own, the masks below
+            // never reach it. The rest of the range starts at bit 0 of this word.
+            toggleSingleBit(self, fromPip - 1, false);
+            fromBitPos = 1;
+        }
         if (toMapIndex == fromMapIndex) {
```

**Why it stops the exploit.** The drain needs the buy at pip 1,126,399 to still read as resting after the sell took it. The sell ends with `unsetBitsRange(1,126,400, 1,126,399)`, and on the original code that clears pip 1,126,400 only. With the fix both pips are cleared, so `getPendingOrderDetail(1,126,399, 1)` returns `isFilled = true`. `cancelAllLimitOrder()` then pays the 69.25 USDT the two filled buys bought and returns the 0.001 USDT left of the sell, and no BUSD. The attack contract is left with 793.78 BUSD when its swap back to USDT asks for 804.14 BUSD, so the swap reverts with `TransferHelper: TRANSFER_FROM_FAILED`, the flash loan is rolled back, and the PairManager keeps its 779.79 BUSD.

The same range start also broke the multi-word branch of the routine: `fromBitPos--` underflows there, so a taker order whose swept range has pip `256 * n - 1` as its lowest pip and spans more than one word reverted with an arithmetic panic, whoever sent it. After the lowest pip is cleared, `fromBitPos = 1` makes that branch clear word `n` from bit 0, and the order executes.

**Provenance.** The fix is derived from the verified PairManager source on [BscScan](https://bscscan.com/address/0x46b0dd60f66b4ece9458aa7088153928ec6d3327#code); the incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133556068785717506). No post-mortem and no fixed redeploy from Position Exchange were found, so this is not something the project is known to have shipped. One correction to the section "The call" above: the snippet there (`MatchingEngineCore`, `fullFillLiquidity()`, `moveForward1Pip`, a `fromBitPos == 0` special case in `unsetBitsRange`) is not the code deployed at the PairManager implementation. The verified source does the matching in `PairManager._internalOpenMarketOrderWithMaxFindingWord`, its `TickPosition` library has no `fullFillLiquidity()`, and its `unsetBitsRange` has no special case for the previous word. In the deployed version the cleared bit is the only fill record for a pip consumed whole, so the fix belongs in `unsetBitsRange` and not in a `fullFillLiquidity()` call.

**Verified with Foundry.** The patched source ([patch/src/contracts/spot-exchange/libraries/exchange/LiquidityBitmap.sol](patch/src/contracts/spot-exchange/libraries/exchange/LiquidityBitmap.sol)) is compiled into `PairManager` with the on-chain contract's exact settings (solc 0.8.2; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix) and etched over the PairManager implementation at the fork block ([patch/runtime/](patch/runtime/0x46b0dd60f66b4ece9458aa7088153928ec6d3327.hex)). The proxy and its storage are untouched. [test/PositionExchange_patch.sol](test/PositionExchange_patch.sol) runs the Playground exploit ([test/2026-12-PositionExchange.sol](test/2026-12-PositionExchange.sol)) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-PositionExchange_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPairManager` (control, original code) | PASS: attacker gains 701.589139942358330284 BUSD; PairManager BUSD 779.791553125880659854 → 0.000023528844825800 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `TransferHelper: TRANSFER_FROM_FAILED`; attacker gains 0 BUSD; PairManager BUSD unchanged at 779.791553125880659854 |
| `test_patched_filledBuyIsNotRefunded` (same orders with dealt capital, so nothing reverts) | PASS: both swept pips are cleared and the taken buy reads as filled; `cancelAllLimitOrder` pays 0 BUSD and 69.247161346387728502 USDT; the PairManager holds 781.539930825516078270 BUSD afterwards |
| `test_patched_makerAndTakerSettleAcrossBoundary` (functionality) | PASS: a taker sells 15 USDT across the boundary and receives 168.621980197070404268 BUSD, the maker claims 14.97 USDT, and a buy the taker never reached stays resting and cancels for exactly its 22.52794 BUSD |
| `test_vulnerable_sweepOverTwoBoundariesReverts` (control, original code) | PASS: an honest sell that sweeps three words down to the last pip of a word reverts with an arithmetic panic |
| `test_patched_sweepOverTwoBoundariesSettles` (functionality) | PASS: the same sell executes, all three pips are cleared, the taker receives 168.629984155249910220 BUSD and the maker claims 14.97 USDT |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the `toggleSingleBit(self, fromPip - 1, false)` line in `LiquidityBitmap.unsetBitsRange`, at the step where the sell clears pip 1,126,399.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-PositionExchange_exp -vv
```

`testExploit` asserts the attacker drains all 779.79 BUSD the PairManager held and keeps 701.589139942358330284 BUSD + 4.825362 USDT. `testControl_NoCancelRefundNoProfit` runs the same order-book sequence without the final `cancelAllLimitOrder()` and asserts it loses money (−75.13 USDT), isolating the double refund of the filled order as the sole source of profit.
