# veRAAC: reward index divides by a stale voting-power snapshot

> **Vulnerability classes:** `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob withdraws 99999900 of 100000000 notified units. Alice's claim reverts |
| **Vulnerable contract** | `VeRAACToken.rewardPerToken` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `setupPositions()` then, after 7 days, `run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reward denominator frozen at notify time |

## TL;DR

`rewardPerToken` divides by `totalVotingPowerAtNotify`, the supply saved when rewards are notified. Alice locks the same amount after that snapshot. After the 7-day period each of them is owed 99999900 units of a 100000000 unit reward. Bob's claim takes 99999900. Alice's claim reverts because 100 units are left.

## Background

Pashov Audit Group's 6 May 2025 Regnum Aurum review, finding C-06, on `veRAACToken`. The report's test locks 100 for Bob, notifies 100 USDT, locks 100 for Alice, warps 7 days, and logs about 99 USDT earned by each. This reduction uses 100000000 raw units, 6-decimal USDT sizing, and a 7-day reward duration. Integer division leaves Bob 99999900 and the contract 100, so the second claim cannot pay. This AuditVault id is the second copy of the same C-06 writeup. Finding 66160 is the other copy. The numbers below are from this run.

## The vulnerable code

```solidity
uint256 totalVeSupply = rData.totalVotingPowerAtNotify;
uint256 rewardPerTokenDelta = (rewardDelta * PRECISION) / totalVeSupply; // @> VULN
```

`notifyRewardAmount` sets `totalVotingPowerAtNotify = totalVotingPower` and never updates it when someone locks later.

```diff
- uint256 totalVeSupply = rData.totalVotingPowerAtNotify;
+ uint256 totalVeSupply = totalVotingPower;
  uint256 rewardPerTokenDelta = (rewardDelta * PRECISION) / totalVeSupply;
```

## Root cause

The index denominator is a snapshot from notification time. Locks that happen after `notifyRewardAmount` increase the live supply and not the snapshot, so each earlier and later locker is paid as if the supply had not grown.

## Preconditions

- Bob has locked before the notification, so the snapshot is his voting power alone.
- Alice locks the same size after the notification and before the period ends.
- Seven days pass. The playground warps between `setupPositions` and `run`. The forge test uses `vm.warp`.

## Attack walkthrough

1. Bob locks 100 tokens for a year. Total voting power is 100.
2. `notifyRewardAmount` pulls in 100000000 units and stores that supply as the snapshot.
3. Alice locks 100. Live supply is 200. The snapshot stays 100.
4. After 7 days, `rewardPerToken` divides the full reward by 100. Each locker is owed 99999900.
5. Bob claims 99999900. Alice's transfer of 99999900 reverts. Her balance stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Bob locks 100 voting power"] --> B["notifyRewardAmount snapshots supply at 100"]
    B --> C["Alice locks 100 more. Live supply is 200"]
    C --> D["VULN: rewardPerToken still divides by 100"]
    D --> E["Each locker is owed 99999900 of 100000000"]
    E --> F["Bob is paid and Alice's claim reverts"]
    C --> G["Control divides by the live supply of 200"]
    G --> H["Control pays each locker 49999900 and both claims succeed"]
```

## Impact

A 100000000 unit reward is accounted as almost 200000000 of claims. Bob, who locked half the final supply, withdraws 99999900 instead of about half. Alice accrued the same inflated amount and cannot withdraw it. The contract retains 100 units of dust. The control, which divides by the current total, pays 49999900 to each and both transfers succeed.

## Remediation

Divide by the current `totalVotingPower` inside `rewardPerToken`, or refresh `totalVotingPowerAtNotify` on every lock that happens during a live reward period. The fixed contract in the forge control uses the live supply.

## Fix

**Divide the reward index by the live voting power and checkpoint it on every lock.**
`rewardPerToken()` takes the current `totalVotingPower` as its denominator instead of
`rData.totalVotingPowerAtNotify`, and `lock()` first calls a new `_updateReward()` that accrues the
index at the old supply and settles the locker's earnings into an appended `rewards` mapping.
`notifyRewardAmount()` records each reward token in an appended `rewardTokens` list so the
checkpoint can reach it. The snapshot field is still written but no longer read; the existing
state variables and the external interface are unchanged.

```diff
     function lock(uint256 amount, uint256 duration) external {
+        _updateReward(msg.sender); // FIX: checkpoint the index before the voting power changes
         require(stakeToken.transferFrom(msg.sender, address(this), amount), "lock");
@@
         RewardData storage r = rewardData[rewardToken];
+        if (r.periodFinish == 0) rewardTokens.push(rewardToken); // FIX: lock() checkpoints every reward token
         r.rewardRate = amount * PRECISION / DURATION;
@@
-        uint256 totalVeSupply = rData.totalVotingPowerAtNotify;
+        uint256 totalVeSupply = totalVotingPower; // FIX: live voting power, not the notify-time snapshot
@@
-        // Use total supply from notification time
-        uint256 rewardPerTokenDelta = (rewardDelta * PRECISION) / totalVeSupply; // @> VULN: denominator is the notify-time snapshot, not the voting power that actually accrued
-        // FIX: divide by the current totalVotingPower so later lockers dilute the index
+        // Use the current total voting power; lock() checkpoints the index before it changes
+        uint256 rewardPerTokenDelta = (rewardDelta * PRECISION) / totalVeSupply;
         return rData.rewardPerTokenStored + rewardPerTokenDelta;
@@
-        return (votingPower[user] * (rpt - userRewardPerTokenPaid[rewardToken][user])) / PRECISION;
+        return (votingPower[user] * (rpt - userRewardPerTokenPaid[rewardToken][user])) / PRECISION
+            + rewards[rewardToken][user]; // FIX: plus the accrual settled at the last checkpoint
@@
         userRewardPerTokenPaid[rewardToken][msg.sender] = rewardPerToken(rewardToken);
+        rewards[rewardToken][msg.sender] = 0; // FIX: the settled accrual is paid out now
         require(ERC20Mini(rewardToken).transfer(msg.sender, amt), "transfer");
@@
+    // FIX: appended state and checkpoint (Synthetix updateReward): accrue the index at the old
+    // supply and settle the user's earnings before lock() changes the voting power.
+    address[] public rewardTokens;
+    mapping(address => mapping(address => uint256)) public rewards;
+
+    function _updateReward(address user) internal {
+        for (uint256 i = 0; i < rewardTokens.length; i++) {
+            address token = rewardTokens[i];
+            RewardData storage r = rewardData[token];
+            uint256 rpt = rewardPerToken(token);
+            rewards[token][user] = earned(user, token);
+            userRewardPerTokenPaid[token][user] = rpt;
+            r.rewardPerTokenStored = rpt;
+            r.lastUpdateTime = _lastTimeRewardApplicable(r.periodFinish);
+        }
+    }
```

**Why it stops the exploit.** The over-accounting comes from dividing the full 7-day reward by
Bob's 100 of voting power while Alice's later lock has raised the supply to 200. With the fix the
99999999 accrued units are divided by 200, so Bob and Alice are each owed 49999900, together
99999800 of the 100000000 notified. The run's check that the claims exceed the notified reward
(`require(owed > NOTIFIED)`) reverts with `not over-accounted`: Bob takes no inflated share and
all 100000000 units stay in `veRAACToken`. Called directly, both claims pay 49999900 and 200
units of rounding dust remain. The checkpoint matters when time passes between a claim and a
later lock: Bob alone for 5 days, a claim, then Alice's lock pays Bob 85714200 and Alice 14285700
in total, with 100 units left.

**Provenance.** Pashov Audit Group's recommendation for C-06 is to use the current total voting
power in `rewardPerToken()` instead of the snapshot; as filed in AuditVault it adds "not sure
about this fix, recheck". No protocol fix commit is public: the May 2025 report is no longer in
`pashov/audits`, the Regnum Aurum contracts repository is private, and the later veRAAC reviews
in `pashov/audits` (for example 2026-03-21) describe a redesigned per-distribution reward system
that reads each user's and the total voting power at the distribution block, not a patch of this
code. Taken alone, the recommendation re-prices time that has already elapsed at the new supply.
Run against the recommendation-only contract, the 5-day-claim-then-lock sequence above pays Bob
71428500 on day 5, then owes Alice 49999900 with only 28571500 left (her claim reverts) and
makes Bob's next `earned()` underflow. The patch therefore adds the standard Synthetix-style
checkpoint before the supply changes (the audited contract has an `updateReward()`, which the
report's test calls). New state is appended after the existing variables. Like the original,
the reduction's `notifyRewardAmount()` restarts the index on each notification; that is
unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re.sol](patch/src/test/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re.sol);
[test/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re_patch.sol](test/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stale_snapshot_overpays_bob_and_bricks_alice` (control, original code) | PASS: Bob paid 99999900, Alice's claim reverts, 100 units left |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: each locker owed 49999900; `run()` reverts with `not over-accounted`; Bob and Alice hold 0, `veRAACToken` keeps 100000000 |
| `test_patched_bothLockersClaimTheirShare` (functionality) | PASS: Bob and Alice each claim 49999900, 200 units of dust remain, a repeat claim reverts with `zero` |
| `test_patched_claimThenLaterLockStaysSolvent` (functionality) | PASS: Bob claims 71428500 on day 5, Alice locks; at day 7 Bob has 85714200, Alice 14285700, 100 left |
| `test_patched_loneLockerEarnsWholeReward` (functionality) | PASS: with no later lock a lone locker is paid 99999900, as before |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `veRAACToken`. "Go to the fix" stops on the division that now uses the
live voting power.

## How to reproduce

```bash
cd 66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re_exp
forge test -vv
```

`test_exploit_stale_snapshot_overpays_bob_and_bricks_alice` warps 7 days and asserts Bob received 99999900, the sum of earned amounts exceeds the notified balance, and Alice's claim reverted. `test_control_current_supply_pays_both` asserts each locker earns 49999900 and both claims pay. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Test setup gist cited by the report: https://gist.github.com/0xbtk/0c1f5e75815d2cf02d3437cbded026ff
