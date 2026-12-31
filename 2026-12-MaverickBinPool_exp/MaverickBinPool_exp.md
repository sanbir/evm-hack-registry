# MaverickBinPool — a swap pays USDT out of every bin it crosses but debits only the one bin holding WBNB

> **Vulnerability classes:** vuln/logic/swap-bin-debit-mismatch · vuln/defi/liquidity-accounting-drain · vuln/access-control/unprotected-pool
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full output: [output.txt](output.txt). It forks BNB Chain at block 137,297,981 and `[PASS] testExploit` plus `[PASS] testControl_NoDrainSwapNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **551.972593763382091916 USDT** — the entire USDT balance of the Maverick v1 USDT/WBNB pool. The attacker kept **546.452867825748270997 USDT** and **0.010593588 WBNB**; the 5.52 USDT difference bought the WBNB on PancakeSwap. The seedless Playground nets the same 546.452867825748270997 USDT. |
| **Vulnerable contract** | Maverick v1 USDT/WBNB pool [`0xAa35220cB1AEb447F5a400c3d5a64D227C319601`](https://bscscan.com/address/0xaa35220cb1aeb447f5a400c3d5a64d227c319601) (unverified; a Maverick v1 fork — its `addLiquidity`/`swap`/`removeLiquidity` and callbacks match Maverick v1 by selector, position NFT `0x23aeaf001e5df9d7410ee6c6916f502b7ac8e9d0`) |
| **Victim** | the pool's other liquidity providers, whose 552 USDT sat in bins at ticks 264-303 and is no longer backed |
| **Attack tx** | [`0x63d1605495f9fe0c787523ce58e6432b88e3995ba9acd7b109f20f3ee5fca12c`](https://bscscan.com/tx/0x63d1605495f9fe0c787523ce58e6432b88e3995ba9acd7b109f20f3ee5fca12c) |
| **Chain / block / date** | BNB Chain / fork block **137,297,981** (one block before the attack tx) / 2026-12-04 |

## TL;DR

A Maverick v1 bin pool organises liquidity into *bins* at discrete ticks. Several bins of different `kind` can sit at the same tick; they share that tick's price but each keeps its own recorded reserves. When a swap crosses a tick it pays its output out of the **whole** reserve recorded at that tick — the sum over every bin there — but it only moves (debits) the single bin that actually holds the token the swap is paying in. Bins at the same tick that hold none of the input token are paid out of yet never decremented, so their recorded reserve becomes phantom: a later `removeLiquidity` returns it in full.

The attacker turns that into a drain:

1. Flash-borrow 2,318.29 USDT from Lista Moolah (no fee) and spend 5.52 USDT on PancakeSwap for 0.0106 WBNB.
2. Nudge the pool's active tick from 774 to 778 with a tiny add/swap/remove.
3. Open **four** bins at tick 778 (kinds 0-3), each recording the pool's whole USDT balance (551.97 USDT). Give WBNB only to the **kind-0** bin; the other three get none.
4. Do a WBNB-in exact-output swap for **twice** the deposit (1,103.95 USDT). The pool pays out 2 × 552 USDT but debits only the kind-0 bin; the three 0-WBNB bins keep their full USDT.
5. Remove all four bins — it returns **3 × 552 USDT**. Repay the flash loan.

Net: the pool's whole 551.97 USDT ends up with the attacker (546.45 USDT after the WBNB it bought), and the honest LPs' bins still record USDT that is no longer in the pool.

The negative control runs the same setup — buy WBNB, move the tick, open the four bins — but skips the step-4 drain swap. A plain deposit-and-remove returns exactly what was deposited, so the round trip only loses the 5.52 USDT spent on WBNB. That isolates the asymmetric swap as the sole source of the gain.

## The call

The pool is an unverified Maverick v1 fork; the accounting below is the Maverick v1 bin-swap settlement its selectors and callbacks match. When a swap crosses a tick and takes `tokenA` (USDT) out, the output is drawn from the tick's **aggregated** `reserveA` (summed across every bin at that tick), but the reserve reduction is applied to only the bin that holds the counter-token being paid in:

```solidity
// swap, settling a tick the price crosses (tokenA = USDT paid out):
amountOut += tickReserveA;                 // @> counts USDT in ALL bins at this tick
...
bins[activeBinId].reserveA -= moved;       // @> debits only the bin holding tokenB (kind 0)
// bins of kinds 1..3 at the same tick are never touched -> their reserveA is now phantom
```

`removeLiquidity` later pays each bin its own recorded `reserveA`:

```solidity
amountA += bins[binId].reserveA;           // returns the phantom reserveA of kinds 1..3 in full
```

So the output paid out of a tick (computed from every bin's reserve) is larger than the reserve the swap actually removes (one bin's), and the gap is withdrawn as free USDT. `mint`/`swap`/`addLiquidity`/`removeLiquidity` are all permissionless with only a reentrancy lock, so a fresh EOA runs every step.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Moolah
    participant P as MaverickPool
    A->>M: flash loan 2318 USDT no fee
    A->>P: move active tick 774 to 778
    A->>P: open four bins each 552 USDT, WBNB only in kind0
    A->>P: WBNB in exact out swap for 1104 USDT
    P->>A: pays 2x 552 USDT but debits only kind0
    A->>P: remove four bins returns 3x 552 USDT
    A->>M: repay flash loan
```

## Fix

**Make a swap debit every bin it pays out of, not just the one holding the counter-token.** The invariant the pool breaks is simple: the USDT paid out of a tick must equal the USDT removed from that tick's bins. Reduce each bin's `reserveA` in proportion to its share of the tick's reserve, so the sum of the reductions equals the amount paid out:

```diff
 // settling a tick the swap crosses (tokenA paid out):
 amountOut += tickReserveA;
-bins[activeBinId].reserveA -= moved;                 // only the counter-token bin is debited
+for (uint256 k = 0; k < binCountAtTick[tick]; k++) { // every bin at the tick is debited
+    uint128 binId = binPositions[tick][k];
+    uint128 share = uint128(uint256(amountOut) * bins[binId].reserveA / tickReserveA);
+    bins[binId].reserveA -= share;
+}
```

**Why it stops the exploit.** The drain depends entirely on paying out of four bins while debiting one. Once the reserve reduction is spread across all four bins in proportion to the USDT each recorded, the three "0-WBNB" bins are decremented by exactly the USDT that was paid from them, so `removeLiquidity` returns only what is actually left — nothing phantom. The round trip then collapses to the negative-control case: a large buy and sell plus the flash-loan repayment, which nets a loss.

An equivalent, stricter fix is to **not merge sibling bins for pricing when they cannot all be settled** — compute the swap output only against the `reserveA` of bins that hold the counter-token and can therefore be debited. Proportional per-bin settlement is the smaller change and preserves multi-kind bins at a tick, which is the intended Maverick v1 behaviour.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222772788838461) and is a follow-up ~39 minutes after a related Maverick-pool incident reported by TenArmor on a different pool. The pool at `0xAa35…9601` is **unverified** on BscScan, so the Solidity above is the Maverick v1 bin-accounting fix the pool's selectors imply, not a fixed redeploy the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-MaverickBinPool_exp -vv
```

`testExploit` asserts the attacker nets exactly 546.452867825748270997 USDT and 0.010593588000637560 WBNB. `testControl_NoDrainSwapNoProfit` runs the same buy-WBNB / move-tick / open-four-bins setup without the drain swap and asserts it loses money (−5.52 USDT), isolating the asymmetric swap as the sole source of profit.
