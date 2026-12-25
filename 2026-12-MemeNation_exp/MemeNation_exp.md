# MemeNation — a dividend payout swaps holders' BNB with no minimum output, triggerable by a 0-token transfer

> **Vulnerability classes:** vuln/defi/no-slippage-protection · vuln/access-control/unprotected-function · vuln/defi/sandwich
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,936,775 and `[PASS] testExploit` plus `[PASS] testControlNoForcedPayout`.

---

## Key info

| | |
|---|---|
| **Loss** | **0.345491803392314564 WBNB** kept by the attacker; MemeNation spent **0.590718323011710338 BNB** of its holders' dividends buying SHIB at the attacker's inflated price in this tx. The same attack ran in two more txs the same day (0.5907 + 1.6359 + 0.6925 ≈ 2.919 BNB of dividends spent). The seedless Playground nets the same 0.345491803392314564 WBNB. |
| **Vulnerable contract** | MemeNation (MEMEN) [`0xeF9a61e7A7c4D2249c740c4c0458c992598c4714`](https://bscscan.com/address/0xef9a61e7a7c4d2249c740c4c0458c992598c4714#code) |
| **Victim** | MemeNation holders, whose BNB dividends are swapped to the reward token (SHIB) at the attacker's price |
| **Attack tx** | [`0x79e16a5a2744258b0af95794297a5c27fc6cfe81665add58ba5e8fdeefd6b70b`](https://bscscan.com/tx/0x79e16a5a2744258b0af95794297a5c27fc6cfe81665add58ba5e8fdeefd6b70b) |
| **Chain / block / date** | BNB Chain / fork block **139,936,775** (one block before the attack tx) / 2026-12-17 |

## TL;DR

MemeNation pays its holders BNB dividends and, to "auto-compound" them, periodically swaps those dividends for a reward token (SHIB) and forwards the reward to holders. That swap is driven from the token's own `_transfer`: **every** transfer that is not from or to an excluded address ends in `_autoPayout()`, which sums the unpaid BNB dividends of the next `AutoPayoutCount` (5) holders and buys SHIB with `swapExactETHForTokensSupportingFeeOnTransferTokens(0, ...)` — **amountOutMin 0**. A transfer of **0 tokens** still satisfies the trigger, so anyone can make the contract buy SHIB as many times as they like, at whatever price the SHIB/WBNB pool has at that instant, with no slippage floor.

That is a textbook sandwich. The attacker flash-borrows 82.78 WBNB from Aave V3, buys SHIB to push the SHIB/WBNB price up, then sends `transfer(recipient, 0)` 49 times. Each 0-token transfer forces MemeNation to spend up to five holders' BNB dividends buying SHIB at the inflated price, with no minimum-output check to stop it. The attacker then sells the SHIB back into the pool those forced buys paid into and repays the loan.

Reproduction: one flash-loaned round trip has MemeNation spend **0.590718 BNB** of holders' dividends and leaves the attacker with **0.345491803392314564 WBNB** of profit — both equal to the on-chain attack tx to the wei. The negative control runs the same WBNB→SHIB→WBNB round trip **without** the 49 forced payouts: with no sandwiched dividend buys to lift the price, the round trip only pays swap fees and *loses* 0.137940 WBNB — so the forced auto-payout is the entire source of the gain.

## The call

`_autoPayout()` is reached from the token's own transfer hook and buys the reward token with a zero minimum output:

```solidity
function _transfer(address from, address to, uint256 amount) internal override {
    super._transfer(from, to, amount);
    if (!isExcluded[from] && !isExcluded[to]) {
        _autoPayout();                       // @> runs on EVERY non-excluded transfer, even amount == 0
    }
}

function _autoPayout() internal {
    // ... advance through the next AutoPayoutCount (5) holders in the payout list,
    //     summing their unpaid BNB dividends into `bnbToSpend` ...
    address[] memory path = new address[](2);
    path[0] = router.WETH();                 // WBNB
    path[1] = rewardToken;                   // SHIB
    router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: bnbToSpend}(
        0,                                   // @> amountOutMin = 0: no slippage floor
        path,
        holder,
        block.timestamp
    );
}
```

Two independent defects compose: the trigger is free (a 0-value transfer reaches `_autoPayout`, so there is no cost or rate limit to forcing a buy), and the forced buy has `amountOutMin = 0` (so it fills at any price, including one the same attacker just manipulated). Either guard alone — a non-zero minimum output, or refusing to pay out on dust/zero transfers — removes the profit.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as AaveV3
    participant R as Pancake
    participant M as MemeNation
    A->>V: flash loan 82 WBNB
    A->>R: buy SHIB to pump price
    loop 49 zero transfers
        A->>M: transfer 0 MEMEN
        M->>R: buy SHIB with dividends minOut 0
    end
    A->>R: sell SHIB back for more WBNB
    A->>V: repay loan plus premium
```

## Fix

**Give the forced payout swap a manipulation-resistant minimum output, and do not pay out on zero/dust transfers.** The sandwich works only because the dividend buy accepts any price (`amountOutMin = 0`) and can be triggered for free by a 0-token transfer. Requiring a non-zero minimum derived from a reference the attacker cannot move in the same transaction (a TWAP or oracle, not the instantaneous pool spot) makes the forced buy revert instead of filling at the inflated price, so there is nothing for the attacker's sell-back to extract.

```diff
 function _autoPayout() internal {
     // ... sum the next holders' unpaid BNB dividends into `bnbToSpend` ...
     address[] memory path = new address[](2);
     path[0] = router.WETH();                 // WBNB
     path[1] = rewardToken;                   // SHIB
+    // Reference rate from a manipulation-resistant source (TWAP / oracle), NOT the pool spot,
+    // then allow a bounded slippage. A sandwiched spot price now fails this floor.
+    uint256 minOut = _expectedRewardOut(bnbToSpend) * (10_000 - MAX_SLIPPAGE_BPS) / 10_000;
     router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: bnbToSpend}(
-        0,                                   // no minimum output: sandwichable
+        minOut,                              // require a manipulation-resistant minimum
         path,
         holder,
         block.timestamp
     );
 }
```

**Why it stops the exploit.** The attacker's profit is the gap between the inflated price MemeNation's forced buys fill at and the real market price. With `minOut` tied to a reference rate, the forced buy either reverts (when the spot is pushed far from the reference) or fills near the fair rate, so the sell-back recovers no premium and the round trip nets a loss — exactly like the negative-control test, which runs the same buy-and-sell without the forced payouts and loses money.

A complementary one-line hardening is to **skip the payout on zero/dust transfers** (`if (amount == 0) return;` before calling `_autoPayout`, or require a minimum transfer size), which removes the free, unlimited trigger even if a slippage floor is not added. The slippage floor is the stronger fix because it protects the payout against sandwiching regardless of how the swap is triggered.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136154297394143654). The MemeNation token source is verified on BscScan; no fixed redeploy was found, so the Solidity above is the recommended patch, reconstructed from the verified source's behaviour, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-MemeNation_exp -vv
```

`testExploit` asserts MemeNation spends 0.590718323011710338 BNB and the attacker keeps 0.345491803392314564 WBNB, both equal to the on-chain attack tx. `testControlNoForcedPayout` runs the same WBNB→SHIB→WBNB round trip without the 49 forced payouts and asserts MemeNation spends nothing and the attacker ends down, isolating the forced dividend payout as the sole source of profit.
