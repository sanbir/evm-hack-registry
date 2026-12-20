# Tokemak: empty reward window strands 500

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in.md -->
<!-- date: 2024-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Tokemak |
| **Finding** | Hexens TOKE-4, AuditVault 53522 |
| **Vulnerable code** | `Rewarder._updateReward` |
| **Harm** | Of 1500 rewards funded, Alice and Bob are paid 500 each and 500 stays in the rewarder with no claimant. The fixed rewarder queues that 500 and pays it. |
| **Chain** | local synthetic |

## TL;DR

`lastUpdateBlock` is updated whenever `rewardPerTokenStored` is nonzero. After Alice exits, the stored index is still `5e18` while supply is 0. Bob's stake at block 10 jumps the cursor over blocks 5 to 10. Those 500 rewards are never assigned.

## The vulnerable code

```solidity
        // @> VULN: lastUpdateBlock moves whenever rewardPerTokenStored > 0, even if totalSupply() is 0
        if (rewardPerTokenStored > 0) {
```

## Root cause

A zero supply does not make the stored reward-per-token zero, but the update still treats a nonzero index as a reason to move the cursor.

## Preconditions

The reward rate is 100 per block, the period ends at block 15, and the clock is a contract variable advanced inside the same transaction.

## Attack walkthrough

1. Fund 1500 and stake Alice 100 at block 0. See [output.txt](output.txt).
2. Alice withdraws at block 5 and is owed 500. The stored index is `5e18`.
3. Bob stakes 100 at block 10. Supply is 0 and the cursor jumps to 10.
4. Bob claims 500 at block 15. Alice is paid 500.
5. The rewarder still holds 500.
6. `queuedRewards` is 0, so nothing can sweep it. The fixed path queues 500 and pays it.

## Diagrams

```mermaid
flowchart TD
    A["Alice earns 500 by block 5"] --> B["Supply is 0 and index is 5e18"]
    B["Supply is 0 and index is 5e18"] --> C["Bob's stake jumps the cursor to 10"]
    C["Bob's stake jumps the cursor to 10"] --> D["Blocks 5 to 10 are skipped"]
    D["Blocks 5 to 10 are skipped"] --> E["500 stays with no claimant"]
```

## Impact

500 of the 1500 funded rewards cannot be claimed. The fixed branch adds that window to `queuedRewards` and the sweep pays 500.

## Remediation

When `totalSupply` is 0, add `(lastBlock - lastUpdate) * rewardRate` to the queued rewards and still snapshot the user's paid index.

## Fix

**Queue empty-window rewards when totalSupply is zero.** `_updateReward` now takes the
`totalSupply() > 0` branch for a live stake. When supply is 0 it adds
`(lastBlockRewardApplicable() - lastUpdateBlock) * rewardRate` to `queuedRewards`, advances
`lastUpdateBlock`, and snapshots the user's paid index. Storage layout and the external
interface stay the same. `RewarderFixed` is unchanged.

```diff
         rewardPerTokenStored = rewardPerToken();
-        // @> VULN: lastUpdateBlock moves whenever rewardPerTokenStored > 0, even if totalSupply() is 0
-        if (rewardPerTokenStored > 0) {
+        // FIX: queue the empty-window rewards when totalSupply is 0, even if the stored index is nonzero
+        if (totalSupply() > 0) {
             if (account != address(0)) {
                 lastUpdateBlock = lastBlockRewardApplicable();
                 earnedRewards = earned(account);
                 rewards[account] = earnedRewards;
                 userRewardPerTokenPaid[account] = rewardPerTokenStored;
             }
+        } else {
+            uint256 newRewards = (lastBlockRewardApplicable() - lastUpdateBlock) * rewardRate;
+            queuedRewards += newRewards;
+            lastUpdateBlock = lastBlockRewardApplicable();
+            if (account != address(0)) {
+                userRewardPerTokenPaid[account] = rewardPerTokenStored;
+            }
         }
```

**Why it stops the exploit.** After Alice exits, supply is 0 and `rewardPerTokenStored` is still
`5e18`. Bob's stake at block 10 used to see that nonzero index, jump `lastUpdateBlock` from 5 to
10, and leave the 500 from that window with no claimant. The patched branch queues those 500.
Alice and Bob are still paid 500 each, `claimQueued` pays the queued 500, and the rewarder holds
0. `run()` then requires `lost == 500 ether` and reverts with `lost`, so the whole run rolls back.

**Provenance.** Hexens TOKE-4 recommends this queued-rewards handling
([report](https://hexens.io/audit-reports/tokemak-autopilot-core-contracts-may-2024)). Tokemak's
public fix ([v2-core-pub commit 840e34d3db](https://github.com/Tokemak/v2-core-pub/commit/840e34d3dbb149668595724617016ffafced591c),
"fix: fix audit issue TOKE4 and TOKE5") instead always writes `lastUpdateBlock` and adds a
one-year `recover()`. Their tests still expect some rewards to remain stuck until recovery, and
that change would not stop this PoC. The patch follows the recommendation. The sample else-branch
omits the `userRewardPerTokenPaid` snapshot; without it Bob would be paid from index 0. The patch
keeps that snapshot, matching the Remediation above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in.sol](patch/src/test/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in.sol);
[test/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in_patch.sol](test/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_empty_window_strands_500` (control, original code) | PASS: 1000 paid, 500 stranded, `queuedRewards` stays 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `lost`; replay of the same sequence queues 500, pays Alice 500, Bob 500 and the queued 500, rewarder holds 0 |
| `test_patched_stakeAndClaimStillPays` (functionality) | PASS: Alice stakes, earns 500 by block 5, claims 500, withdraws; supply returns to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed rewarder. "Go to the fix" stops on `queuedRewards += newRewards` when
Bob stakes at block 10 and the empty window is queued.

## How to reproduce

```bash
cd 53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in_exp
forge test -vv
```
