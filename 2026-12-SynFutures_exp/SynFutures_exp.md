# SynFutures — a flash-loaned trade burst moves the pool's own internal mark and the settlement pays out on it

> **Vulnerability classes:** vuln/oracle/internal-mark-manipulation · vuln/defi/flash-loan-amm-manipulation · vuln/logic/unbounded-execution-guard
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Base at block 73,405,938 and `[PASS] testExploit` plus `[PASS] testControl_DepositWithdrawNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **306,352.969709 USDC** drained from the SynFutures V3 pool on one representative transaction; the attacker nets **301,349.568568 USDC** (about 5K USDC is left behind in the Gate). The seedless Playground nets the same 301,349.568568 USDC. |
| **Vulnerable contract** | SynFutures V3 pool proxy [`0x04d72Fb4803b4E02F14971e5bD092375Eb330749`](https://basescan.org/address/0x04d72Fb4803b4E02F14971e5bD092375Eb330749) (impl `0xc4f8…5272`, **unverified** on Basescan) |
| **Victim** | The pool and its liquidity providers (the Oyster AMM / Gate custody) |
| **Attack tx** | [`0x1a29b79b716a692d4fd9758a6f01dc88395ad95059f4ea2d27f643c6f645f894`](https://basescan.org/tx/0x1a29b79b716a692d4fd9758a6f01dc88395ad95059f4ea2d27f643c6f645f894) |
| **Chain / block / date** | Base / fork block **73,405,938** (one block before the attack tx) / 2026-12-21 |

## TL;DR

SynFutures V3 (Oyster AMM) settles perpetual positions against the pool's **own internal AMM mark** with no TWAP and no price bound. Every `trade()` in the attack is sent with both execution guards opened: the price-limit tick is the extreme `+/-300000` (the max tick, i.e. no price bound) and the 16-bit stability-fee-ratio guard is `0xffff` (max, i.e. no fee bound). With the guards open, a single transaction can walk the pool's mark anywhere.

The attacker flash-borrows about 168.38M USDC from Morpho Blue (fee 0), seeds 21 unprivileged trader accounts, and pushes the pool's internal mark up with large longs at tick `+300000`. Against that skewed mark, 18 identical accounts each open the same `236.957437e18` base position on a 25,000 USDC margin and unwind it with the mirror short at tick `-300000`. Each account settles out at about 46,190 USDC — roughly 21,190 USDC more than its margin. The accounts that funded the mark push (0, 1, 2) lose money, and the net across all 21 accounts is the attacker's profit.

Reproduction: one flash-loaned round trip drains **306,352.969709 USDC** from the pool and leaves the attacker with **301,349.568568 USDC** after repaying Morpho. A benign deposit-and-withdraw round trip through the Gate — with no mark-manipulation trades — returns exactly the margin and nets zero, so the self-funded trade burst is the entire source of the gain.

This is the same failure family as reading a live spot oracle: the pool uses its own instantaneous mark as the settlement price, and a burst of self-funded trades moves that price inside one block. SynFutures publicly described the incident as market manipulation rather than a smart-contract bug; the pool implementation is unverified on Basescan, so this PoC does not cite a specific faulty line — it reconstructs the on-chain effect from the trace plus the public Oyster AMM SDK layouts.

## The call

Each `trade()` carries a price-limit tick and a fee-ratio guard. The attack sends them fully open, and the pool settles against the mark the trades themselves just moved:

```solidity
// Every trade() word packs the extreme tick and the open fee guard (decoded from the trace):
//   tick = +/-300000  (0x6b2965db / 0x04b2965db sentinel = no price bound)
//   ratioGuard = 0xffff (no fee bound)
t.trade(POOL, [w0, w1]); // @> VULN: unbounded trade walks the pool's own settlement mark
```

With no TWAP and no per-transaction bound on how far the mark can move, the longs at tick `+300000` lift the mark, the 18 harvesting accounts open against it, and the mirror shorts at `-300000` close out — every position settling on the moved mark.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Morpho
    participant G as Gate
    participant P as Pool
    A->>M: flash loan 168M USDC no fee
    A->>G: deposit margin across 21 accounts
    A->>P: longs at the high tick push the mark up
    A->>P: 18 accounts open the same position
    A->>P: mirror shorts at the low tick unwind
    A->>G: withdraw the inflated settlements
    A->>M: repay the flash loan
```

## Fix

**Settle positions against a manipulation-resistant mark, not the pool's instantaneous spot mark.** The drain works because the price the pool uses to settle each perpetual position is the same mark the attacker's own trades move within the transaction. Anchoring settlement to a time-weighted mark (or an external reference), so a burst of trades inside one block cannot move the settlement price, removes the payout. Because the implementation is unverified on Basescan, the diff below is the recommended one-point change written against the inferred settlement path, not a redeploy the project is known to have shipped.

```diff
 function _settle(Position memory pos) internal view returns (int256 pnl) {
-    // Settles against the pool's own instantaneous AMM mark, which a single
-    // transaction can walk with large self-funded trades at the extreme ticks.
-    uint256 mark = _spotMark();
+    // Settle against a time-weighted mark so a burst of trades inside one block
+    // cannot move the settlement price. A single flash-loaned transaction can no
+    // longer push the mark and harvest the inflated settlement.
+    uint256 mark = _twapMark(TWAP_WINDOW);
     pnl = _pnl(pos, mark);
 }
```

**Why it stops the exploit.** The gain needs the mark that settles the 18 harvesting positions to be the mark the accounts 0/1/2 trades just pushed to tick `+300000`. With a TWAP-anchored settlement mark, the push is averaged away over the window, so when the accounts open and then unwind inside the same block they settle at essentially the pre-attack price and get back only their margin minus fees — exactly like the negative-control test. A complementary hardening is to reject trades whose price-limit tick is the extreme sentinel or whose fee-ratio guard is `0xffff`, so a caller cannot fully disable the execution bounds in the first place; the TWAP settlement is the smaller change and addresses the root cause (a manipulable settlement price) directly.

> **Provenance.** SynFutures described the incident as market manipulation with no smart-contract vulnerability, and the pool implementation (`0xc4f8…5272`) is not verified on Basescan, so neither the exact faulty line nor an official fixed redeploy is available. The reconstruction above decodes the packed `trade`/`add`/`place`/Gate words from the public [oyster-sdk](https://github.com/SynFutures/oyster-sdk) layouts (plus the one observed trade-guard field) and reproduces the on-chain drain to the wei; the Solidity patch is the recommended design fix written to that description.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SynFutures_exp -vv
```

`testExploit` rebuilds all 89 packed words from decoded named fields and asserts they match the on-chain trace byte for byte, then asserts the pool drain (306,352.969709 USDC) and the attacker net (301,349.568568 USDC) to the wei. `testControl_DepositWithdrawNoProfit` runs a plain deposit-and-withdraw round trip through the Gate with no mark-manipulation trades and asserts it returns exactly the margin, isolating the self-funded trade burst as the sole source of profit.
