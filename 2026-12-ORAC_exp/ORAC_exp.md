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

**Advance `lastTime` to the current time, so missed days cannot be claimed in a batch.** The change is one assignment in `recyclePair()`: `lastTime += 86400` becomes `lastTime = block.timestamp`. The first call after any idle period still burns 0.25% of the pair's ORAC and syncs, and it closes the gate for the next 24 hours instead of for one of the missed days. Storage layout, immutables and the external interface are unchanged.

```diff
     function recyclePair() external {
         if(block.timestamp >= lastTime + 86400) {
-            lastTime += 86400;
+            lastTime = block.timestamp;
             address pair = usdtPair;
             super._transfer(pair, deadAddress, balanceOf(pair)/400);
             IPancakePair(pair).sync();
```

**Why it stops the exploit.** The drain needs 192 burns in one transaction to cut the pair's ORAC reserve by 38% while its USDT stays put. On the patched code the exploit still loops 192 times, but only the first call passes the gate: it sets `lastTime` to the block's timestamp and burns 15,331.45 of the 6,132,579.77 ORAC left in the pair (0.25%). For the other 191 calls `block.timestamp >= lastTime + 86400` is false, so they do nothing. The sell-back then pays close to the market rate, and the swap fees plus ORAC's 5% sell fee leave the attack contract 361.35 USDT short of the flash loan. Moolah's pull-back fails with `transferFrom reverted` and the whole transaction is rolled back: the pair keeps its 6,612.24 USDT and the attacker gets nothing. One burn is worth about 17.28 USDT to the attacker (a loss of 361.35 USDT against 378.63 USDT for the same round trip with no burn at all), far less than the fees, so the round trip also loses money when it is paid for with the attacker's own capital instead of a flash loan.

**Provenance.** The fix is derived by us; it is not something the project is known to have shipped. The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133221557904560403). We found no post-mortem and no fixed redeploy. The patch is written against the ORAC source verified on [BscScan](https://bscscan.com/address/0xa204f98e95009537cfa1d70e70c1214d83ba0ca9#code), which reproduces the deployed bytecode (solc 0.8.17). Setting `lastTime = block.timestamp` forgives skipped days instead of letting them be paid out later, which fits a mechanism that is meant to nudge the price once a day. The contract also has an owner-only `setTime()`, so the owner could have closed the window by hand; that does not remove the cause, because the backlog builds up again whenever `recyclePair()` goes uncalled for more than a day.

**Verified with Foundry.** The patched source ([patch/src/ORAC.sol](patch/src/ORAC.sol)) is compiled with the on-chain token's exact settings and etched over ORAC at the fork block ([patch/runtime/](patch/runtime/0xa204f98e95009537cfa1d70e70c1214d83ba0ca9.hex)); the immutables `usdtPair` and `_decimals` are carried over from the deployed code, and `vm.etch` replaces only the code, so ORAC's balances and `lastTime` are preserved. [test/ORAC_patch.sol](test/ORAC_patch.sol) runs the Playground exploit ([test/2026-12-ORAC.sol](test/2026-12-ORAC.sol)) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-ORAC_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker gains 2,270.352472034279048696 USDT; pair USDT 6,612.241423147409203222 → 4,341.888951113130154526; `lastTime` moves 192 days |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `transferFrom reverted`; attacker gains 0; pair USDT stays 6,612.241423147409203222; the pair's ORAC, Moolah's USDT and `lastTime` are unchanged |
| `test_patched_ownCapitalRoundTripLoses` (same round trip, own capital, patched code) | PASS: 192 `recyclePair()` calls burn once, 15,331.449434824246733305 ORAC (exactly 1/400 of the pair's 6,132,579.773929698693322049); the round trip nets −361.353282141807480181 USDT and the pair ends with more USDT than it started with |
| `test_patched_dailyRecycleStillWorks` (functionality) | PASS: the first call burns 0.25% of the pair's ORAC (1,436,413.50) to the dead address, syncs the reserves and sets `lastTime` to now; no second burn in the same block or 86,399 seconds later; at 86,400 seconds the next burn (1,432,822.47 ORAC) goes through, once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on `lastTime = block.timestamp` in `recyclePair()`, the line that runs once in the patched replay where the original ran 192 times.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-ORAC_exp -vv
```

`testExploit` asserts the attacker nets positive USDT (measured 2,270.352472034279048696). `testControl_NoRecyclePairNoProfit` runs the same buy-and-sell round trip without `recyclePair()` and asserts it loses money, isolating the vulnerable call as the sole source of profit.
