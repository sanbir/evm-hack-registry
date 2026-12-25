# CosmicSignatureGame — a bid off an expired round deadline only nudges it one increment, so the main prize is claimable in the same transaction

> **Vulnerability classes:** vuln/logic/stale-deadline · vuln/logic/missing-upper-bound-check · vuln/access-control/unprotected-function
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Arbitrum One at block 534,012,454 and `[PASS] testExploit` plus `[PASS] testControl_SmallOvershootClaimReverts`.

---

## Key info

| | |
|---|---|
| **Loss** | **12.387355321356632906 ETH** net (the attacker took the **13.982973931727342145 ETH** main prize and paid one **1.595618610370709239 ETH** bid). The seedless Playground nets the same 12.387355 ETH. |
| **Vulnerable contract** | CosmicSignatureGame proxy [`0x6a714Ae7B5b6eA520F6BCA23d2E609C4Fd5863F2`](https://arbiscan.io/address/0x6a714Ae7B5b6eA520F6BCA23d2E609C4Fd5863F2) (impl CosmicSignatureGameV3 [`0xc1b97E1b0baC86248653B18706dbC5c8898c5c06`](https://arbiscan.io/address/0xc1b97E1b0baC86248653B18706dbC5c8898c5c06#code)) |
| **Victim** | The game's ETH prize pool (68.32 ETH at the fork block) and the honest last bidder who should have won the round |
| **Attacker** | EOA [`0x194ed91aF11A0884bcd0ae8B66bF75572726f7FC`](https://arbiscan.io/address/0x194ed91aF11A0884bcd0ae8B66bF75572726f7FC) via attack contract [`0xe89bFcdE839b8DB3dA7A9a637cc78f3a0ad93C59`](https://arbiscan.io/address/0xe89bFcdE839b8DB3dA7A9a637cc78f3a0ad93C59) |
| **Attack tx** | [`0x4316456f1cd6a3ec9cc52c7360f9d7641ef55f15debaf07774498da975529f28`](https://arbiscan.io/tx/0x4316456f1cd6a3ec9cc52c7360f9d7641ef55f15debaf07774498da975529f28) |
| **Chain / block / date** | Arbitrum One / fork block **534,012,454** (one block before the attack tx) / 2026-12-17 |

## TL;DR

CosmicSignatureGame is a last-bidder game. Each ETH bid is supposed to keep the round alive by pushing a deadline (`mainPrizeTime`) forward, and once that deadline passes the last bidder may call `claimMainPrize()` to take a percentage of the whole contract balance as the main ETH prize. In `CosmicSignatureGameV3` the deadline extension is **additive off the stored value and never rebased to now**:

```solidity
mainPrizeTime += getMainPrizeTimeIncrement();   // one increment, no max(mainPrizeTime, block.timestamp)
```

At the fork block the round's deadline had already elapsed by **3862 seconds** while one increment is only **3709 seconds**, and nobody had claimed. The attacker places a single ordinary bid: that makes it the last bidder, but the bid adds just one 3709-second increment to the stale `mainPrizeTime`, which leaves the deadline **153 seconds still in the past**. `claimMainPrize()`'s gate only checks the lower bound — `if (!(block.timestamp >= mainPrizeTime)) revert MainPrizeEarlyClaim(...)` — with no upper bound and nothing that invalidates a stale deadline, so the fresh last bidder claims the full main prize in the same transaction. `bidWithEth` and `claimMainPrize` are both public and unguarded.

Reproduction: one bid of 1.595618 ETH takes the 13.982973 ETH main prize, netting **12.387355 ETH**, matching the reported ~12.39 ETH loss. The negative control runs the identical bid-then-claim sequence from a state whose deadline is stale by *less* than one increment; there the single bid pushes the deadline into the future and `claimMainPrize()` reverts, so the attacker only loses the bid — isolating the stale-by-more-than-one-increment condition as the entire cause.

## The call

`MainPrizeCommonV2._extendMainPrizeTime`, called from `_bidCommon` on every bid after the first of a round:

```solidity
function _extendMainPrizeTime() internal {
    unchecked {
        uint256 mainPrizeTimeIncrement_ = getMainPrizeTimeIncrement();
        mainPrizeTime += mainPrizeTimeIncrement_;    // @> additive off a possibly-stale value, not rebased to block.timestamp
    }
}
```

Because the extension never clamps `mainPrizeTime` up to `block.timestamp` first, a bid placed when the deadline is already further in the past than one increment lands a deadline that is *still* in the past. The claim gate then passes immediately.

## Diagram

```mermaid
flowchart TD
    A[Round deadline already expired by more than one increment] --> B[Attacker bids once and becomes last bidder]
    B --> C[mainPrizeTime plus one increment is still in the past]
    C --> D[claimMainPrize gate checks only the lower bound]
    D --> E[Attacker takes the 13.98 ETH main prize in the same tx]
```

## Fix

**Rebase the deadline up to the present before extending it** — restore the clamp the V1 contract had (`mainPrizeTime = max(mainPrizeTime, block.timestamp) + increment`). After the fix, a single bid off an expired deadline sets `mainPrizeTime` to at least `block.timestamp + increment`, which is strictly in the future, so `claimMainPrize()` reverts with `MainPrizeEarlyClaim` and the attacker only loses the bid.

```diff
 function _extendMainPrizeTime() internal {
     unchecked {
         uint256 mainPrizeTimeIncrement_ = getMainPrizeTimeIncrement();
-        mainPrizeTime += mainPrizeTimeIncrement_;
+        // Rebase to the present before extending: a bid off an already-expired deadline must push it
+        // into the future, not merely nudge a stale value one increment.
+        uint256 base_ = mainPrizeTime >= block.timestamp ? mainPrizeTime : block.timestamp;
+        mainPrizeTime = base_ + mainPrizeTimeIncrement_;
     }
 }
```

**Why it stops the exploit.** The attack needs the post-bid deadline to remain `<= block.timestamp`. With the clamp, the smallest value a bid can set is `block.timestamp + increment`, so after any single bid `getDurationUntilMainPrize()` is positive and the claim gate rejects the claim — exactly the behaviour the negative-control test exercises. The intended game flow is unchanged: a bid during a live round still extends the deadline by one increment off the larger of the current deadline and now.

> **Provenance.** The incident was flagged by [SlowMist](https://x.com/SlowMist_Team/status/2133411401456853314). The game is open source ([PredictionExplorer/Cosmic-Signature](https://github.com/PredictionExplorer/Cosmic-Signature)); the project's own fuzz model notes that V1 clamped to `block.timestamp` and V2 does not, so the diff above restores the V1 behaviour.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-CosmicSignatureGame_exp -vv
```

`testExploit` asserts the attacker nets positive ETH (measured 12.387355321356632906, `assertGe(netProfit, 12 ether)`). `testControl_SmallOvershootClaimReverts` runs the same bid-then-claim from a state stale by less than one increment and asserts the claim reverts, isolating the stale-deadline overshoot as the sole source of profit.
