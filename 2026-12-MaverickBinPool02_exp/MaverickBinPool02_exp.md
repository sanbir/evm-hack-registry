# MaverickBinPool02 — a bin-pool swap pays out of every bin at a tick but debits only one

> **Vulnerability classes:** vuln/defi/liquidity-accounting · vuln/logic/incomplete-debit · vuln/defi/bin-reserve-manipulation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 137,300,601 and `[PASS] testExploit` plus `[PASS] testControl_NoFourBinNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **267.625063820919561051 USDT** and all **7.293128 USDC** drained from the Maverick v1 USDT/USDC pool (it held 274.93 USDT and was left with 7.30). The attacker netted **270.815561696918627881 USDT** — more than the pool's USDT loss because the USDC leg is sold back through PancakeSwap. The seedless Playground nets the same 270.815561 USDT. |
| **Vulnerable contract** | Maverick v1 USDT/USDC pool [`0xf7cfCA5380452540eE6CBbbA4FB6267073Ae2F0a`](https://bscscan.com/address/0xf7cfca5380452540ee6cbbba4fb6267073ae2f0a) (unverified; same factory and code as the pool of the first MaverickBinPool incident) |
| **Victim** | Liquidity providers of the pool (e.g. Maverick position NFT #738) |
| **Attack tx** | [`0xa5700ca8d4e6d01a3f4af083fdee0cf1f03cf1ba2bbf2235a917508fcace5485`](https://bscscan.com/tx/0xa5700ca8d4e6d01a3f4af083fdee0cf1f03cf1ba2bbf2235a917508fcace5485) |
| **Chain / block / date** | BNB Chain / fork block **137,300,601** (one block before the attack tx) / 2026-12-04 |

## TL;DR

Maverick v1 concentrates liquidity in **bins** at discrete ticks, and a single tick can hold several bins of different *kinds* (0 static, 1 right, 2 left, 3 both). When the active tick holds more than one bin, the pool pays a swap out of the tick's combined liquidity but only subtracts the amount paid from **the kind-0 bin**. The other bins at the tick keep their recorded reserves even though the swap spent against them.

The attacker exploits this at a tick they fully control. They deposit four bins at one tick: kind 0 gets `X` USDT and 1 wei of USDC, and kinds 1-3 are sized 1000 wei of USDT smaller so Maverick rounds their USDC deposit to **zero**. A USDC-in swap for `2X` USDT is then paid out of all four bins, but the debit lands only on kind 0. The three 0-USDC bins still record their full `X` USDT each, so withdrawing the four bins returns `3X` USDT — `X` more than was deposited. `X` is exactly the USDT the pool's honest LP bins held.

This pool, unlike the first MaverickBinPool victim, was in ordinary use, so the active tick (14) held real LP liquidity and the LPs' USDC sat in the ticks just above. The attack therefore opens with an **ordinary swap**: it adds a USDC-only bin at a tick above every LP bin (18), buys the pool's whole USDC balance with USDT at the pool's own price (7.30 USDT for 7.29 USDC), which moves the active tick up to the attacker's bin, and removes that bin. Every honest LP bin now holds USDT only, below the active tick, and the four-bin step runs at the attacker's tick exactly as above. A no-fee Lista Moolah flash loan of 2,199.44 USDT supplies the working capital.

Reproduction: one flash-loaned transaction takes **267.63 USDT** and all **7.29 USDC** out of the pool and nets the attacker **270.82 USDT**. The same entry *without* the four-bin step (a plain ordinary-swap round trip) only pays fees and **loses 4.11 USDT**, so the four-bin accounting trick is the entire source of the gain.

## The call

The four undersized bins plus a swap that pays out of all of them but debits only kind 0:

```solidity
// kind 0 holds X USDT + 1 wei USDC; kinds 1-3 are 1000 wei of USDT smaller, so they take 0 USDC.
add(tokenId, 0, X, 1);
for (uint8 k = 1; k < 4; k++) add(tokenId, k, X - 1000, 100);

// A USDC-in swap for 2X USDT is paid out of all four bins at the tick but debits only kind 0.
pool.swap(address(this), 2 * X, false, true, 0, ""); // @> pays 2X, debits one bin

// Removing the four bins returns 3X USDT — X more than was deposited.
remove(tokenId, 4);
```

The three kind-1/2/3 bins hold no USDC and are never debited, yet the swap's `2X` USDT payout is drawn against the tick's combined liquidity. Their recorded USDT survives the swap, and the withdrawal pays it out of reserves the pool no longer has.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Moolah
    participant P as MaverickPool
    participant D as PancakeSwap
    A->>M: flash loan 2199 USDT no fee
    A->>D: swap part of USDT to USDC
    A->>P: buy pools USDC move active tick up
    A->>P: open four bins kinds 0 to 3
    A->>P: swap 2X USDT out debits only kind 0
    A->>P: withdraw four bins returns 3X USDT
    A->>D: sell USDC back to USDT
    A->>M: repay flash loan
```

## Fix

**Settle a swap against every bin it was paid from, not just the kind-0 bin.** When a swap consumes liquidity at a tick that holds several bins, the amount paid out must be subtracted from each contributing bin in proportion to its share of the tick's liquidity, so no bin's recorded reserves can exceed what the pool actually holds. Debiting one bin while paying from all of them is the whole bug.

Schematically, the pool's per-tick swap settlement changes from a single-bin debit to a loop over the kinds present at the tick:

```diff
 // settle a swap that was paid out of the active tick `t`
-// BUG: the whole payout is charged to the kind-0 bin only
-Bin storage bin0 = bins[t][0];
-bin0.reserveA -= amountAOut;
-bin0.reserveB -= amountBOut;
+// each bin at the tick is debited in proportion to its share of the tick's liquidity
+uint256 tickLiquidity = tickLiquidityOf(t);
+for (uint8 kind = 0; kind < 4; kind++) {
+    Bin storage bin = bins[t][kind];
+    if (bin.liquidity == 0) continue;
+    bin.reserveA -= FullMath.mulDiv(amountAOut, bin.liquidity, tickLiquidity);
+    bin.reserveB -= FullMath.mulDiv(amountBOut, bin.liquidity, tickLiquidity);
+}
```

**Why it stops the exploit.** The attack profits because the `2X` USDT payout is charged only to the kind-0 bin, leaving the three 0-USDC bins recording `X` USDT each that the pool no longer holds. With the proportional debit, each of the four bins is reduced by its share of the payout, so the sum of the bins' recorded USDT always equals the pool's USDT balance. Withdrawing the four bins returns exactly what they are owed after the swap — no bin keeps phantom USDT — and the round trip nets a fee loss, exactly like the `testControl_NoFourBinNoProfit` negative control. Honest LP bins at other ticks are untouched by swaps that never reach their tick, so the fix changes nothing for normal use.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222772788838461) and shares its root cause with the first MaverickBinPool incident (another sender, 20 minutes earlier). The two victim pools are **unverified** on BscScan (bytecode only; same factory and code size as the Maverick v1 pools), so the exact source is not available and no fixed redeploy was found. The Solidity above is a schematic of the corrected swap accounting, a recommendation rather than something the project is known to have shipped; the patch tier (an etched runtime fix) is therefore skipped for this incident.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-MaverickBinPool02_exp -vv
```

`testExploit` asserts the attacker nets exactly 270.815561696918627881 USDT and logs the pool's 267.63 USDT / 7.29 USDC loss. `testControl_NoFourBinNoProfit` runs the same ordinary-swap entry without the four-bin step and asserts it loses money, isolating the bin-accounting trick as the sole source of profit.
