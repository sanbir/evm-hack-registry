# Ajna H-05 — cross-pool reward-cap underflow bricks unstake / claimRewards

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l.md -->

Real, local (no-fork) reproduction. It deploys the **real** audited Ajna
`ERC20PoolFactory` / `PositionManager` / `RewardsManager` / two `ERC20Pool`s
(vendored unmodified under `src/ajna/`), drives **real reserve-auction burns** in
both pools, and shows a legitimate staker's NFT getting permanently locked by an
arithmetic underflow in the audited `RewardsManager`.

```bash
_shared/run-poc/run_poc.sh 20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l_exp -vvvvv
```

Sources: [AuditVault finding #20073](https://github.com/Auditware/AuditVault/blob/main/findings/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l.md), [Ajna repository](https://github.com/code-423n4/2023-05-ajna) @ commit `276942bc2f97488d07b887c8edceaaab7a5c3964`.

## Root cause

`RewardsManager` tracks the rewards handed out **per epoch across ALL pools**:

```solidity
mapping(uint256 => uint256) public rewardsClaimed;        // epoch => rewards claimed  (all pools)
mapping(uint256 => uint256) public updateRewardsClaimed;  // epoch => update rewards    (all pools)
```

but the reward **cap** it compares against is computed from a **single pool's**
burn (`src/ajna/src/RewardsManager.sol:719-725`):

```solidity
uint256 rewardsCap            = Maths.wmul(UPDATE_CAP, totalBurned);          // THIS pool only
uint256 rewardsClaimedInEpoch = updateRewardsClaimed[curBurnEpoch];          // ALL pools
if (rewardsClaimedInEpoch + updatedRewards_ >= rewardsCap) {
    updatedRewards_ = rewardsCap - rewardsClaimedInEpoch;                     // @audit underflow if global > per-pool cap
}
```

The same bug exists in `_calculateNewRewards` (`RewardsManager.sol:546-549`,
`newRewards_ = rewardsCapped - rewardsClaimedInEpoch_`). When a large pool has
pushed the shared `updateRewardsClaimed[epoch]` above a *small* pool's per-pool
`rewardsCap`, the subtraction underflows (Solidity 0.8 panic `0x11`) and reverts.
Because this code runs inside `stake` / `unstake` / `claimRewards` /
`updateBucketExchangeRatesAndClaim`, every one of those actions reverts for the
small pool — the staked NFT (an LP position) is permanently trapped.

## Exploit walkthrough (concrete numbers from the passing test)

1. A staker stakes a real LP-NFT in a **big** pool and a **small** pool (epoch 0).
2. Both pools run a **real reserve-auction burn** -> burn epoch 1:
   * big pool burns **84.12 AJNA**  -> per-pool cap `0.1 * 84.12 = 8.41 AJNA`
   * small pool burns **8.45 AJNA** -> per-pool cap `0.1 * 8.45 = 0.845 AJNA`
3. `updateBucketExchangeRatesAndClaim(bigPool)` records the shared tracker
   `updateRewardsClaimed[1] = 4.21 AJNA`.
4. The small pool staker calls `unstake` -> `_updateBucketExchangeRates` computes
   `rewardsCap(0.845) - updateRewardsClaimed[1](4.21)` -> **arithmetic underflow -> revert**.
   `claimRewards` reverts identically.

**Harm:** the small pool staker's NFT stays locked in `RewardsManager`
(`ownerOf == RewardsManager`); they can never unstake or claim. A baseline
snapshot in the test confirms the same `unstake` succeeds when the shared tracker
is still 0, isolating the cross-pool contamination as the cause.

```mermaid
sequenceDiagram
    participant Big as Big pool real burn 84.12 AJNA
    participant Small as Small pool real burn 8.45 AJNA
    participant RM as RewardsManager real
    participant Staker
    Staker->>RM: stake(smallNFT) at epoch 0
    Big->>RM: updateBucketExchangeRatesAndClaim(bigPool)
    Note over RM: updateRewardsClaimed[1] = 4.21 AJNA<br/>shared across ALL pools
    Staker->>RM: unstake(smallNFT)
    Note over RM: rewardsCap = 0.1 * 8.45 = 0.845 AJNA<br/>0.845 - 4.21 -> underflow
    RM-->>Staker: revert panic 0x11
    Note over Staker: NFT + LP permanently locked
```

## Fix

**Saturate an over-cap epoch reward to zero.** `_calculateNewRewards` and `_updateBucketExchangeRates` still cap a pool's reward at `REWARD_CAP` (80% of the AJNA burned in that pool) and `UPDATE_CAP` (10%). When the epoch's rewards already claimed are above that pool's cap, the remaining reward is 0. When they are at or under the cap, the remaining reward is still `cap - claimed`. Storage layout and the external interface stay the same. This is the check Ajna shipped in [ajna-core `b24eceed`](https://github.com/ajna-finance/ajna-core/commit/b24eceed58) (`#831`).

```diff
             // set claim reward to difference between cap and reward
-            newRewards_ = rewardsCapped - rewardsClaimedInEpoch_;
+            newRewards_ = rewardsClaimedInEpoch_ > rewardsCapped ? 0 : rewardsCapped - rewardsClaimedInEpoch_;
```

```diff
                     // if update reward is greater than cap, set to remaining difference
-                    updatedRewards_ = rewardsCap - rewardsClaimedInEpoch;
+                    updatedRewards_ = rewardsClaimedInEpoch > rewardsCap ? 0 : rewardsCap - rewardsClaimedInEpoch;
```

**Why it stops the exploit.** The Playground seeds `updateRewardsClaimed[1]` to 100 AJNA. This pool's reserve auction is only kicked, so `totalBurned` is 0 and `rewardsCap` is 0. The old line computes `0 - 100 AJNA` and panics, leaving the LP NFT in `RewardsManager`. The patched line yields 0. `unstake` transfers the NFT back to the staker, `updateRewardsClaimed[1]` stays 100 AJNA, and the staker's AJNA balance stays 0. `proven` is false, so `run()` reverts with `DoS not demonstrated`. Profit stays 0.

The same two-pool burn as the control records `updateRewardsClaimed[1]` = 4.206056707728013 AJNA after the big pool updates (84.121134154560157180 AJNA burned, cap 8.412113415456015718 AJNA). That is above the small pool's cap of 0.8449445282025756 AJNA (8.449445282025756001 AJNA burned). `claimRewards` and `unstake` both succeed, the small NFT returns to the staker, the big pool's NFT stays staked, and the tracker stays 4.206056707728013 AJNA.

With the tracker set to one wei under the big pool's cap, the first update pays that wei and the tracker equals the cap. The uncapped reward on that burn is 4.206056707728013 AJNA, inside the cap, so an untouched tracker still pays it in full.

**Provenance.** Code4rena H-05 (issue 440) recommended setting the remainder to zero when the epoch's claimed rewards already exceed the pool cap. MikeHathaway confirmed it. Ajna shipped that ternary in `RewardsManager.sol` at commit `b24eceed`. The same expression is applied at the audited lines 549 and 725. This reproduction's `calculateRewards` for the small stake is 0, so the run enters the update-cap site (line 725) and leaves `_calculateNewRewards` unentered. The patched copies re-point relative imports at the original sources so they compile from `patch/src`; those lines do not change the reward math.

**Verified with Foundry.** Patched manager: [patch/src/src/ajna/src/RewardsManager.sol](patch/src/src/ajna/src/RewardsManager.sol). The playground exploit imports it from [patch/src/test/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l.sol](patch/src/test/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l.sol). Tests: [test/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l_patch.sol](test/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H05_cross_pool_underflow_locks_small_pool_stake` (control, original code) | PASS: big pool burns 84.121134154560157180 AJNA, small pool burns 8.449445282025756001 AJNA, `updateRewardsClaimed[1]` is 4.206056707728013 AJNA, above the small cap of 0.8449445282025756 AJNA; `unstake` and `claimRewards` revert |
| `test_patched_exploitBlocked` (same burns, patched code) | PASS: `claimRewards` and `unstake` succeed, the small NFT returns to the staker, the big NFT stays staked, tracker stays 4.206056707728013 AJNA |
| `test_patched_playgroundSeedDoesNotLockNft` (Playground seed of 100 AJNA) | PASS: burned 0, cap 0; `run()` reverts with `DoS not demonstrated`; a direct `unstake` returns the NFT and pays 0 AJNA |
| `test_patched_underCapPaysRemainder` (tracker one wei under the cap) | PASS: uncapped reward is 4.206056707728013 AJNA, under the big-pool cap of 8.412113415456015718 AJNA; the capped update stops at that cap |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed rewards manager. "Go to the fix" stops on the `unstake` call, where the remaining update reward is 0 and the lock check reverts with `DoS not demonstrated`.
