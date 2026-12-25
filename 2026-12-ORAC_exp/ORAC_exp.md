# ORAC — a public recyclePair burns the pair reserve once per missed day, all in one transaction

> **Vulnerability classes:** vuln/logic/time-catchup · vuln/access-control/unprotected-function · vuln/defi/reserve-manipulation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 137,113,683 and `[PASS] testExploit` plus `[PASS] testControl_NoRecyclePairNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **2,270.352472034279048696 USDT** drained from the ORAC/USDT pair (it held 6,612.24 USDT; all of the loss went to the attacker). The seedless Playground nets the same 2,270.352472 USDT. |
| **Vulnerable contract** | ORAC token [`0xa204f98E95009537Cfa1D70e70c1214d83Ba0ca9`](https://bscscan.com/address/0xa204f98e95009537cfa1d70e70c1214d83ba0ca9#code) |
| **Victim** | ORAC/USDT PancakeSwap pair [`0xb9fC1f801d27e6C75930A6246a58A6f643CdD06B`](https://bscscan.com/address/0xb9fc1f801d27e6c75930a6246a58a6f643cdd06b) (its LP holders) |
| **Attack tx** | [`0xd67ac84893387cf226f83ab13b3c48879389e06ec0f4773e713f576f2f9f186d`](https://bscscan.com/tx/0xd67ac84893387cf226f83ab13b3c48879389e06ec0f4773e713f576f2f9f186d) |
| **Chain / block / date** | BNB Chain / fork block **137,113,683** (one block before the attack tx) / 2026-12-03 |

## TL;DR

`ORAC.recyclePair()` is meant to burn 0.25% of the ORAC/USDT pair's ORAC balance once per day and re-sync the pair, nudging the ORAC price up. It is permissionless and, each time the daily gate opens, it advances its clock by exactly one day (`lastTime += 86400`) instead of jumping to the present. No one had called it for 192 days, so a single transaction could call it 192 times before the gate closed, removing `1 - 0.9975^192 = 38%` of whatever ORAC the pair held at that moment while never touching the pair's USDT.

An attacker first empties the pair of almost all its ORAC. ORAC blocks ordinary buys from the pair (`require(from != pair, 'can not buy')`) unless the receiver is the Staking contract, so the buy is routed to Staking and then swept out with `Staking.buyORAC(0, 0)`, which forwards the Staking contract's whole ORAC balance to the caller. The attacker then runs `recyclePair()` 192 times on the little ORAC left in the pair, shrinking the ORAC reserve by 38% with the USDT reserve unchanged, and sells the ORAC back into a pool that now pays far more USDT per ORAC. The USDT working capital is a no-fee flash loan of all the USDT Lista Moolah holds.

Reproduction: one flash-loaned round trip takes **2,270.35 USDT** (34.3% of the pair's USDT) and leaves it with 4,341.89 USDT. A benign buy-and-sell round trip with no `recyclePair()` only pays fees and *loses* 378.63 USDT — so `recyclePair()` is the entire source of the gain.

## The call

```solidity
function recyclePair() external {                                     // no access control
    if (block.timestamp >= lastTime + 86400) {
        lastTime += 86400;                                            // @> advances ONE day, not to now
        address pair = usdtPair;
        super._transfer(pair, deadAddress, balanceOf(pair) / 400);    // burns 0.25% of the pair's ORAC
        IPancakePair(pair).sync();                                    // reserves now reflect the burn
    }
}
```

Because `lastTime` only ever steps forward one day, a 192-day gap means the gate stays open for 192 consecutive calls in the same block. Each call burns 0.25% of the *current* pair ORAC balance and syncs, so the ORAC reserve compounds down 38% while USDT stays put — exactly the imbalance an AMM pays out on.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Moolah
    participant S as Staking
    participant O as ORAC
    participant P as Pair
    A->>M: flash loan all USDT no fee
    A->>S: buy ORAC with Staking as receiver
    A->>S: buyORAC 0 0 to collect ORAC
    loop 192 missed days
        A->>O: recyclePair
        O->>P: burn 1 of 400 ORAC then sync
    end
    A->>P: sell ORAC back for more USDT
    A->>M: repay flash loan
```

## Fix

**Advance `lastTime` to the present instead of stepping it one day at a time.** The one-point change is `lastTime += 86400` → `lastTime = block.timestamp`. After the first `recyclePair()` in a block, `lastTime` equals `block.timestamp`, so every later call in the same block (and same transaction) sees `block.timestamp >= lastTime + 86400` as false and does nothing. At most one 0.25% burn can happen per block no matter how many days were skipped.

```diff
 function recyclePair() external {
     if (block.timestamp >= lastTime + 86400) {
-        lastTime += 86400;
+        lastTime = block.timestamp;
         address pair = usdtPair;
         super._transfer(pair, deadAddress, balanceOf(pair) / 400);
         IPancakePair(pair).sync();
     }
 }
```

**Why it stops the exploit.** The drain needs 192 burns in one transaction to move the ORAC reserve 38%. With `lastTime = block.timestamp`, the attacker's first `recyclePair()` closes the gate for the rest of the block, so only one burn (0.25%) lands. The ORAC reserve barely moves, the sell-back gets essentially the market rate, and the round trip — now just a large buy and sell plus the flash-loan repayment — nets a loss, exactly like the negative-control test. The intended behaviour is preserved: once a real day elapses the gate reopens for a single burn.

An equivalent fix is to **cap the catch-up to one burn per call** by making the gate non-accumulating (for example, only act when `block.timestamp - lastTime < 2 * 86400`, or track a per-block guard). Setting `lastTime = block.timestamp` is the smaller change and forgives skipped days rather than letting them be claimed in a batch, which is the safe default for a soft price-nudging mechanism.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133221557904560403). The ORAC token source is verified on BscScan; no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-ORAC_exp -vv
```

`testExploit` asserts the attacker nets positive USDT (measured 2,270.352472034279048696). `testControl_NoRecyclePairNoProfit` runs the same buy-and-sell round trip without `recyclePair()` and asserts it loses money, isolating the vulnerable call as the sole source of profit.
