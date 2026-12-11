# Regnum Aurum: updateUserRewards adds stored rewards on top of themselves and one staker takes the whole pool

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66159-c-05-double-counting-stored-rewards-causes-reward-inflation.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 200 reward tokens claimed from a 100 accrual. The other staker's 100 is booked against an empty gauge |
| **Vulnerable contract** | `BaseGauge._calculatePendingRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Pending rewards include the stored balance, and the caller adds that sum onto the stored balance again |

## TL;DR

`_calculatePendingRewards` returns `storedRewards + userShare`. `updateUserRewards` then does `rewards += pending`. The first call, with nothing stored, books the fair 100. The index is checkpointed, so the next share is 0, but the helper still returns the stored 100. The second call makes rewards 200. The third makes them 400. `claimRewards` pays the gauge's entire 200 balance. The other staker is still booked for 100 and the contract is empty. Returning only the new share pays 100 and leaves 100.

## Background

Pashov Audit Group's Regnum Aurum review dated 2025-05-06, finding C-05. The report walks the same helper: a stored balance of 100 is returned again and added, then 200 is returned and added, doubling on every call. The published test drains the notified reward after three `updateUserRewards` calls.

## The vulnerable code

```solidity
function _calculatePendingRewards(address token, address user) internal view returns (uint256) {
    uint256 storedRewards = rewards[token][user];
    uint256 userShare = _pendingShare(token, user);
    // @> VULN: pending already contains storedRewards, and the caller adds it onto rewards again
    return storedRewards + userShare;
}
```

The caller is:

```solidity
uint256 pending = _calculatePendingRewards(token, msg.sender);
if (pending > 0) {
    rewards[token][msg.sender] += pending;
    userRewardPerTokenPaid[token][msg.sender] = rewardPerTokenStored[token];
}
```

## Root cause

The helper's return value is a total, not a delta. Adding a total onto the same storage word counts the old balance twice. After the paid index catches up, `userShare` is 0 and each later call still adds the whole stored balance.

## Preconditions

- The caller has a 100 stake and an unpaid index gap of 1e18, so the new share is 100. Stored rewards start at 0.
- Another account already has 100 stored and is checkpointed, so they accrue nothing new.
- The gauge holds 200 reward tokens, 100 for each account.

## Attack walkthrough

1. The first `updateUserRewards` reads stored rewards of 0 and returns 100. Rewards become 100 and the index is checkpointed.
2. The second call returns 100 plus a zero share. Rewards become 200.
3. The third call returns 200. Rewards become 400. No time passes between the calls.
4. `claimRewards` caps the payout at the 200 token balance and transfers all of it.
5. The other account is still booked for 100. The gauge balance is 0.
6. The control adds only `_pendingShare`. Three updates still book 100. The claim pays 100 and leaves 100.

## Diagrams

```mermaid
flowchart TD
    A["Unpaid share is 100 and stored rewards are 0"] --> B["First update books 100 and checkpoints the index"]
    B --> C["VULN: the next pending value is the stored 100 plus a zero share"]
    C --> D["Second update stores 200 and the third stores 400"]
    D --> E["claimRewards pays the gauge balance of 200"]
    E --> F["The other staker is still owed 100 against an empty gauge"]
```

## Fix

**Return only the newly accrued share from _calculatePendingRewards.** The helper now returns
`_pendingShare(token, user)` and no longer reads `rewards[token][user]`. `updateUserRewards` keeps
adding the result onto `rewards`, which is correct once the result is a delta. Only the helper's body
changes; the storage layout, the interface and `updateUserRewards` / `claimRewards` are as before.

```diff
     function _calculatePendingRewards(address token, address user) internal view returns (uint256) {
-        uint256 storedRewards = rewards[token][user];
-        uint256 userShare = _pendingShare(token, user);
-        // @> VULN: pending already contains storedRewards, and the caller adds it onto rewards again
-        return storedRewards + userShare;
+        // FIX: return only the newly accrued share (a delta). The stored balance
+        // rewards[token][user] is not read here: every caller adds the result onto it,
+        // so including it would count it twice.
+        return _pendingShare(token, user);
     }
```

**Why it stops the exploit.** The attack needs the second and third `updateUserRewards` calls to add
the stored balance again. With the fix the first call still books the fair 100 and checkpoints the
index; the second call gets a new share of 0, so `pending` is 0, nothing is written, and the booked
balance stays at 100. The run's check that it doubled to 200 (`require(bookedTwice == ACCRUAL * 2)`)
reverts with `twice` and the whole run is rolled back: nothing is claimed, the gauge keeps all 200
reward tokens and the other staker's 100 stays covered. Doing the same three updates and the claim
from the same seeded state pays the staker 100 and leaves 100 in the gauge.

**Provenance.** Pashov Audit Group's recommendation for C-05: return only the delta from
`_calculatePendingRewards()`, or overwrite instead of adding at the call sites. No protocol fix
could be checked: the Pashov report the finding links (`RegnumAurum-security-review_2025-05-06.md`)
is no longer in `pashov/audits`, and the Regnum Aurum contracts repository is private. The patch
takes the first option. In the audited gauge several call sites add the helper's result (the
`updateUserRewards` path, the reward-update hooks, and a view that returns `rewards + pending`), and
a delta makes all of them correct with one change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66159-c-05-double-counting-stored-rewards-causes-reward-inflation.sol](patch/src/test/66159-c-05-double-counting-stored-rewards-causes-reward-inflation.sol);
[test/66159-c-05-double-counting-stored-rewards-causes-reward-inflation_patch.sol](test/66159-c-05-double-counting-stored-rewards-causes-reward-inflation_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_three_updates_drain_the_pool` (control, original code) | PASS: booked 100, 200, 400; 200 claimed, gauge empty, other staker still booked for 100 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `twice`; gauge keeps 200, staker received 0; the same three updates then book 100 and the claim pays 100, leaving 100 |
| `test_patched_rewardsAccrueOnceAndBothStakersClaim` (functionality) | PASS: repeated updates stay at 100, an index rise from 1e18 to 1.5e18 adds 50 (150 total), staker claims 150 and the other staker claims 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the second call's `return`, where the
helper hands back a share of 0 instead of the stored 100.
