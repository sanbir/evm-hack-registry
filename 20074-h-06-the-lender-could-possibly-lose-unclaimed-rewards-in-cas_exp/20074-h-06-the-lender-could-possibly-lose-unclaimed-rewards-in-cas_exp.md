# Ajna H-06 — a bankrupt bucket wipes a lender's already-earned staking rewards

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas.md -->

Real, local (no-fork) reproduction. It deploys the **real** audited Ajna
`ERC20PoolFactory` / `PositionManager` / `RewardsManager` / `ERC20Pool`
(vendored unmodified under `src/ajna/`), stakes a real LP position, accrues
**real, claimable AJNA rewards** through a real reserve-auction burn, then drives
a **real liquidation + settle** that bankrupts the staked bucket — and shows the
already-earned rewards collapse to zero.

```bash
_shared/run-poc/run_poc.sh 20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas_exp -vvvvv
```

Sources: [AuditVault finding #20074](https://github.com/Auditware/AuditVault/blob/main/findings/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas.md), [Ajna repository](https://github.com/code-423n4/2023-05-ajna) @ commit `276942bc2f97488d07b887c8edceaaab7a5c3964`.

## Root cause

When a bucket goes bankrupt after a lender's deposit, `PositionManager` treats the
whole tracked position as gone — `getPositionIndexesFiltered` filters the bucket
out and `getLP` returns `0` whenever `depositTime <= bankruptcyTime`
(`src/ajna/src/PositionManager.sol`), and `memorializePositions` zeroes
`position.lps` (L192-199):

```solidity
if (position.depositTime != 0) {
    if (_bucketBankruptAfterDeposit(pool, index, position.depositTime)) {
        position.lps = 0;   // @audit wipes tracked LP without ever claiming rewards
    }
}
```

`RewardsManager.calculateRewards` / `_calculateAndClaimRewards` iterate over
`getPositionIndexesFiltered(tokenId)`. So the moment the bucket is marked bankrupt,
the position's rewards drop to `0` — **including rewards that were already earned
and claimable while the bucket was solvent.** Claiming rewards has no bankruptcy
requirement, but the position is erased before those rewards can be claimed, so
they are lost. (Sponsor acknowledged the behaviour is by-design/coupling-avoidance;
it is reported as H-06.)

## Exploit walkthrough (concrete numbers from the passing test)

1. A lender mints an LP-NFT in the top bucket (index 3696) and stakes it (epoch 0).
2. Deep book liquidity + two borrowers are set up; interest accrues for 400 days.
3. A **real reserve-auction burn** advances the pool to burn epoch 1. The staked
   position now has real, claimable rewards:
   `calculateRewards(tokenId, 1) = ` **140.78 AJNA**.
4. A **real liquidation** of the large borrower (`kick` -> `take` -> `settle`)
   consumes the top bucket's deposit and marks it **bankrupt**.
5. The exact same query now returns `calculateRewards(tokenId, 1) = ` **0**, and
   `getLP(tokenId, 3696) = 0`. Unstaking pays the staker **0 AJNA**.

**Harm:** the lender loses **140.78 AJNA** of rewards they had already earned while
the bucket was solvent (measured claimable in step 3, wiped in step 4).

```mermaid
sequenceDiagram
    participant Lender
    participant RM as RewardsManager real
    participant Pool as ERC20Pool real
    Lender->>RM: stake LP-NFT in bucket 3696 (epoch 0)
    Pool->>Pool: reserve-auction burn -> epoch 1
    Lender->>RM: calculateRewards(tokenId, 1)
    RM-->>Lender: 140.78 AJNA (claimable)
    Pool->>Pool: kick + take + settle bad debt -> bucket 3696 bankrupt
    Lender->>RM: calculateRewards(tokenId, 1)
    Note over RM: getPositionIndexesFiltered drops bankrupt bucket<br/>getLP returns 0 (depositTime <= bankruptcyTime)
    RM-->>Lender: 0 AJNA  (140.78 AJNA lost)
```

## Fix

**Keep already-earned staking rewards after bucket bankruptcy.** `calculateRewards` and `_calculateAndClaimRewards` walk `getPositionIndexes` instead of `getPositionIndexesFiltered`, and `_calculateNextEpochRewards` skips a bucket only when that burn's timestamp is after the bucket's `bankruptcyTime`. The stake-time LP snapshot and the exchange rate already recorded for an earlier burn still count. Storage layout and the external interface are unchanged, and `getLP` still returns 0 for a bankrupt bucket, so the wiped shares stay unredeemable.

```diff
-        uint256[] memory positionIndexes = positionManager.getPositionIndexesFiltered(tokenId_);
+        // Bankrupt buckets stay in the list. Rewards use the stake-time LP snapshot,
+        // so a later bankruptcy must not drop AJNA already earned while the bucket was solvent.
+        uint256[] memory positionIndexes = positionManager.getPositionIndexes(tokenId_);
```

```diff
             bucketIndex = positionIndexes_[i];
+            // This burn is after the bucket went bankrupt: the LP was already wiped,
+            // so later exchange-rate growth belongs to new lenders, not this stake.
+            if (_burnAfterBucketBankruptcy(tokenId_, bucketIndex, ajnaPool_, nextEpoch)) {
+                unchecked { ++i; }
+                continue;
+            }
             BucketState memory bucketSnapshot = stakes[tokenId_].snapshot[bucketIndex];
```

**Why it stops the exploit.** The AJNA amount is `lpsAtStakeTime` times the exchange-rate increase already stored for that burn. Dropping the bucket from the index list was the only reason `calculateRewards` fell from 140.775803109829697076 AJNA to 0 after `settle`. The same burn is not after `bankruptcyTime`, so the patched manager still returns that amount and `unstake` pays it. The playground's `require(rewardAfter == 0)` then reverts with `expected rewards wiped after bankruptcy`.

**Provenance.** [H-06](https://code4rena.com/reports/2023-05-ajna) (issue 329) recommended claiming rewards before `memorializePositions` zeroes tracked LP. Ajna disputed that, because it would couple `PositionManager` to `RewardsManager`, and [ajna-finance/audits](https://github.com/ajna-finance/audits) marks H-06 Acknowledged, not Fixed. No later protocol patch of this path was found. This PoC never memorializes again: the loss is `getPositionIndexesFiltered` hiding the stake snapshot. The patch applies that recommendation's intent inside `RewardsManager` only. It does not preserve redeemable LP.

**Verified with Foundry.** Patched manager: [patch/src/src/ajna/src/RewardsManager.sol](patch/src/src/ajna/src/RewardsManager.sol). The playground exploit imports it from [patch/src/test/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas.sol](patch/src/test/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas.sol). Tests: [test/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas_patch.sol](test/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H06_bankrupt_bucket_wipes_already_earned_rewards` (control, original code) | PASS: rewards fall from 140.775803109829697076 AJNA to 0; unstake pays 0 |
| `test_patched_exploitBlocked` (same liquidation, patched code) | PASS: after bankruptcy, `calculateRewards` is still 140.775803109829697076 AJNA and `unstake` pays that amount; `getLP` stays 0 |
| `test_patched_solventUnstakePaysAccruedRewards` (bucket never bankrupts) | PASS: unstake pays the same 140.775803109829697076 AJNA and the LP stays tracked |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed rewards manager. "Go to the fix" stops on `calculateRewards` after bankruptcy, where the earned AJNA is still returned and the wipe assertion reverts. `RewardsManager` is created by the exploit and has no source view here; **View the fix** shows its diff.
