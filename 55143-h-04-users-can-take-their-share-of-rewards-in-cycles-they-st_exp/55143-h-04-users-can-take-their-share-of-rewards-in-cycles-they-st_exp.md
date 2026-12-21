# Surge — a claimant takes rewards funded after they unstaked

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Surge (StakingVault) |
| **Finding** | Shieldify H-04, AuditVault 55143 |
| **Vulnerable code** | `unstake` sets `r.cycleEnd = cycleId` |
| **Harm** | The claimant takes 1000 reward tokens that were accepted after the unstake. The control pays 0. |
| **Chain** | local synthetic |

## TL;DR

`stake` records `cycleStart` as the current cycle and `unstake` records `cycleEnd` as the current cycle, whatever fraction of that cycle the user actually spent staked. `claimRewardsToOwed` then pays every cycle in that closed window from the live `_rewardPoolRewards` balance. A user who stakes in cycle 1, rolls into cycle 2, and unstakes before any reward is accepted still has cycle 2 inside the window. The next `acceptPositionManagerRewards(1000)` lands in cycle 2. Once cycle 2 ends, the claim pays all 1000. Freezing the owed amount at unstake pays 0, and the 1000 stays in the cycle.

## The vulnerable code

```solidity
require(r.cycleStart != 0, "No claimable reward");
require(r.cycleEnd == 0, "Claimable reward is not active");
require(r.cycleStart <= cycleId, "Claimable reward is start cycle invalid");
// @> VULN: cycleEnd is the in-progress cycle, so rewards funded after this unstake stay inside the claim window.
r.cycleEnd = cycleId;
```

The reward deposit is the report's line:

```solidity
_rewardPoolRewards[poolId][cycleId] += amountPerPool;
```

`claimRewardsToOwed` then does `reward * r.shares / shares` for every cycle from `cycleStart` through `cycleEnd`, with no snapshot of the reward balance at unstake.

```diff
- r.cycleEnd = cycleId;
- // later claim reads the live cycle reward
+ uint256 owed = _rewardPoolRewards[poolId][cycleId] * r.shares / _rewardPoolShares[poolId][cycleId];
+ r.cycleEnd = cycleId;
+ // claim pays `owed` only, so a later acceptPositionManagerRewards is not included
```

## Root cause

The claim window is a pair of cycle indexes, not a record of rewards that accrued while the user was staked. Setting `cycleEnd` to the in-progress cycle keeps that cycle claimable after the user has left. Rewards accepted into it afterwards are paid in full on the next cycle boundary. The report's example is the same shape: a user who leaves during pool 4's cycle 3 comes back when cycle 4 starts and takes that cycle's rewards, including deposits made after the unstake.

## Preconditions

One reward pool. The user stakes 100 shares in cycle 1. The cycle rolls forward, copying those shares onto cycle 2, and the user unstakes immediately. No reward has been accepted yet, so a fair freeze is 0. `acceptPositionManagerRewards` then mints 1000 into cycle 2. The cycle index advances once more so the claim is allowed. No `block.timestamp` change is required.

## Attack walkthrough

1. Stake 100. `cycleStart` is 1 and the pool records 100 shares on cycle 1.
2. End cycle 1. The 100 shares are copied onto cycle 2.
3. Unstake. `r.cycleEnd` becomes 2, the cycle that is still open.
4. Accept 1000 rewards. They are added to cycle 2, after the user has left.
5. End cycle 2. `currentCycleId` is 3, so cycle 2 is claimable.
6. `claimRewardsToOwed` pays `1000 * 100 / 100`. The claimant receives 1000 and cycle 2's reward balance is 0.

The control vault computes the owed amount inside `unstake`, before the 1000 is accepted. That amount is 0. The later claim transfers nothing and leaves the 1000 in cycle 2.

## Diagrams

```mermaid
flowchart TD
    A["Stake 100 in cycle 1"] --> B["Shares roll to cycle 2"]
    B --> C["Unstake: cycleEnd is set to cycle 2"]
    C --> D["1000 rewards are accepted into cycle 2"]
    D --> E["Cycle 2 ends"]
    E --> F["claimRewardsToOwed pays the live 1000"]
    F --> G["Control froze owed at unstake and pays 0"]
```

## Impact

The claimant receives 1000 reward tokens for cycle 2 even though every one of those tokens was accepted after `unstake`. A staker who was actually in the pool for that deposit is paid nothing from it, because the balance is zeroed by this claim. The fixed path pays 0 to the departed user and leaves the 1000 in the cycle for whoever was staked when it arrived.

## Remediation

Snapshot the user's share of `_rewardPoolRewards` at unstake and pay only that snapshot. Do not pay the live balance of a cycle the user has already left.

## Fix

**Freeze the caller's share of the open cycle at unstake.** `closeCycle` records `reward * r.shares / poolShares` for the cycle being closed, subtracts that share from the cycle, and `claimRewardsToOwed` adds the snapshot instead of reading the closing cycle's live balance. Completed cycles are still paid from the balance they already held. The storage addition is one mapping appended after `_rewardPoolRewards`. The function signatures are unchanged.

```diff
     mapping(uint256 => mapping(uint256 => uint256)) public _rewardPoolRewards;
+    // Share of the open cycle frozen at unstake. Appended; earlier slots stay put.
+    mapping(address => uint256) internal frozenCycleReward;
```

```diff
     function closeCycle(address user, uint256 cycleId) external {
         require(msg.sender == address(this), "vault");
         ClaimableReward storage r = _userRewardPoolClaimableReward[user][POOL];
-        // @> VULN: cycleEnd is the in-progress cycle, so rewards funded after this unstake stay inside the claim window.
+        uint256 poolShares = _rewardPoolShares[POOL][cycleId];
+        uint256 reward = _rewardPoolRewards[POOL][cycleId];
+        // FIX: freeze this user's share of the open cycle and take it out of the pool.
+        uint256 owed = reward * r.shares / poolShares;
+        frozenCycleReward[user] = owed;
+        _rewardPoolRewards[POOL][cycleId] = reward - owed;
+        _rewardPoolShares[POOL][cycleId] = poolShares - r.shares;
         r.cycleEnd = cycleId;
         require(r.cycleEnd == cycleId, "cycle not closed");
     }
```

```diff
         uint256 c = r.cycleStart;
-        while (c <= r.cycleEnd) {
+        // Completed cycles only. The closing cycle was frozen in closeCycle.
+        while (c < r.cycleEnd) {
             uint256 reward = _rewardPoolRewards[POOL][c];
             uint256 shares = _rewardPoolShares[POOL][c];
             uint256 slice = reward * r.shares / shares;
             paid += slice;
             _rewardPoolRewards[POOL][c] = reward - slice;
             c += 1;
         }
+        paid += frozenCycleReward[msg.sender];
+        frozenCycleReward[msg.sender] = 0;
         rewardsToken.transfer(msg.sender, paid);
```

**Why it stops the exploit.** The run stakes 100, rolls those shares onto cycle 2, and unstakes while cycle 2's reward balance is 0, so the snapshot is 0. `acceptPositionManagerRewards(1000)` then adds 1000 to cycle 2. The claim pays the snapshot, not that 1000, and `require(paid == 1000)` reverts with `did not take 1000`. The run rolls back. The same calls without that require return `paid` 0 and leave the 1000 in cycle 2; the vault's token balance is 1000.

**Provenance.** Shieldify H-04 recommends distributing rewards more fairly ([Surge security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md)). The report has no sample code, and the team response is Acknowledged, with no fix commit. The snapshot is that recommendation applied to this reduction. Removing the caller's shares from the cycle keeps a staker who is still in it whole: Alice, who leaves a 1000-token cycle, receives 500, and Bob receives 900 after a further 400 is accepted. The report also describes a partial cycle on entry. This run stakes before any reward is accepted, so `stake` is unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st.sol](patch/src/test/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st.sol). [test/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st_patch.sol](test/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st_patch.sol) runs the same `Exploit` against it.

```bash
cd 55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_takes_rewards_funded_after_unstake` (control, original code) | PASS: attacker balance 1000, cycle 2 emptied |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `did not take 1000`; the same calls without that require pay 0 and leave 1000 in cycle 2 |
| `test_patched_accruedShareIsPaidAndLaterDepositsStay` (functionality) | PASS: 650 paid (250 from the completed cycle + 400 frozen at unstake); the later 1000 stays in cycle 2 |
| `test_patched_twoStakersKeepTheirOwnAccrual` (functionality) | PASS: Alice receives 500, Bob receives 900 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on the snapshot stored in `closeCycle`.

## How to reproduce

```bash
cd 55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md
- Reduced from `StakingVault.sol` as quoted in that review (`r.cycleEnd = cycleId`, `_rewardPoolRewards[poolId][cycleId] += amountPerPool`, `claimRewardsToOwed`). The report lists the repository as `surge-contracts` with commit N/A.
