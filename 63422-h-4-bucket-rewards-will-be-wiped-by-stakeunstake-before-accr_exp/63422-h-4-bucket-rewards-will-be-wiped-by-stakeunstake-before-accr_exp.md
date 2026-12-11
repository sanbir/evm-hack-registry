# Super DCA — H-4: Bucket rewards wiped by stake/unstake before accrue

> **Vulnerability classes:** state-update · reward-theft · reward-accounting

> **Reproduction:** self-contained Foundry PoC, forge-std only.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `platform/sherlock` · `state-update` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — up to 100% of pending bucket rewards lost |
| **Protocol** | SuperDCAStaking |
| **Vulnerable code** | `unstake` sets `lastRewardIndex = rewardIndex` without settling |
| **Bug class** | Index reset without accrual |
| **Finding** | Sherlock · 2025-09-super-dca · #63422 |

---

## TL;DR

After rewards accrue on a bucket, any stake/unstake resets `lastRewardIndex` to current `rewardIndex`. Subsequent `accrueReward` sees delta 0 → paid = 0.

## The vulnerable code

```solidity
info.lastRewardIndex = rewardIndex; // @> VULN in unstake/stake
// FIX: settle pending bucket rewards first
```

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Staking
    participant Gauge
    User->>Staking: stake
    Note over Staking: rewards accrue index 50 to 100
    User->>Staking: unstake 1 wei
    Note over Staking: lastRewardIndex equals 100
    Gauge->>Staking: accrueReward
    Staking-->>Gauge: paid equals 0
```

## Impact

Stakers lose accrued rewards whenever stake/unstake races before gauge settlement.

## Fix

**Settle a bucket's pending rewards before stake/unstake resets its index.** `TokenRewardInfo`
gains a `pendingReward` field. `stake` and `unstake` call a new internal
`_accumulatePendingRewards(info)` that adds the bucket's unpaid delta to `pendingReward` before they
set `lastRewardIndex = rewardIndex`, and `accrueReward` pays `pendingReward` plus the new delta,
then clears it. This is the fix Super DCA shipped
([PR #41](https://github.com/Super-DCA-Tech/super-dca-gauge/pull/41)). No state variable is added,
moved or retyped (the new field is appended to the struct stored in the mapping), and the external
functions keep their signatures; the public `tokenRewardInfoOf` getter now also returns `pendingReward`.

```diff
     struct TokenRewardInfo {
         uint256 stakedAmount;
         uint256 lastRewardIndex;
+        uint256 pendingReward; // FIX: rewards settled by stake/unstake, paid on the next accrueReward
     }
@@
+    /// @dev FIX: settle the bucket's pending delta before stake/unstake moves lastRewardIndex.
+    function _accumulatePendingRewards(TokenRewardInfo storage info) internal {
+        if (info.stakedAmount > 0) {
+            uint256 delta = rewardIndex - info.lastRewardIndex;
+            if (delta > 0) {
+                info.pendingReward += delta; // simplified as in accrueReward: delta itself is the payable amount
+            }
+        }
+    }
+
     function stake(address token, uint256 amount) external {
         if (amount == 0) revert SuperDCAStaking__ZeroAmount();
         _updateRewardIndex();
         TokenRewardInfo storage info = tokenRewardInfoOf[token];
+        _accumulatePendingRewards(info); // FIX: settle pending rewards before the index reset below
         info.stakedAmount += amount;
         info.lastRewardIndex = rewardIndex;
@@
         _updateRewardIndex();
 
+        _accumulatePendingRewards(info); // FIX: settle pending rewards before the index reset below
+
         info.stakedAmount -= amount;
-        info.lastRewardIndex = rewardIndex; // @> VULN: resets bucket lastRewardIndex without settling pending rewards — accrueReward delta becomes 0
-        // FIX: settle/accrue pending bucket rewards before updating lastRewardIndex
+        info.lastRewardIndex = rewardIndex; // safe now: the delta up to rewardIndex is already in pendingReward
@@
         uint256 delta = rewardIndex - info.lastRewardIndex;
-        paid = delta; // simplified: delta itself is the payable amount
+        paid = info.pendingReward + delta; // FIX: pay the settled rewards too (simplified: delta itself is the payable amount)
         info.lastRewardIndex = rewardIndex;
+        info.pendingReward = 0; // FIX: settled rewards are paid out once
     }
```

**Why it stops the exploit.** The attack is a 1-wei `unstake` after 100 s of rewards and before the
gauge's `accrueReward`. With the fix, `unstake` first moves the bucket's 1e17 delta (100 s at 1e15
per second) into `pendingReward`; the index reset that follows still makes the delta 0, but
`accrueReward` now pays `pendingReward + 0 = 1e17`, the full amount, instead of 0. The PoC's check
that the payout was wiped (`require(paid == 0, ...)`) reverts with
`pending bucket rewards wiped by unstake reset` and the run is rolled back.

**Provenance.** Super DCA's fix for H-4, [PR #41](https://github.com/Super-DCA-Tech/super-dca-gauge/pull/41)
(merge commit `e7863d3`), applied to the PoC's reduced `SuperDCAStaking`. The reduced contract pays
the delta itself, so the patched accumulator adds `delta` where the real one adds
`Math.mulDiv(info.stakedAmount, delta, 1e18)`. The real PR also updated `previewPending()`, which
the reduced contract does not have.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr.sol](patch/src/test/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr.sol);
[test/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr_patch.sol](test/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `accrueReward` pays 0 after the 1-wei unstake; 1e17 of rewards wiped |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `pending bucket rewards wiped by unstake reset`; replaying stake → 100 s → unstake 1 wei → `accrueReward` pays 1e17 |
| `test_patched_stakeUnstakeAccrueFlow` (functionality) | PASS: rewards across stake, stake, unstake (50 + 30 + 20 s) are paid once as 1e17, a second accrue pays 0, `pendingReward` is cleared, unstake returns all 300e18 DCA |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops where `unstake` saves the 1e17 delta into
`pendingReward` before resetting the index.

## Sources

- [AuditVault #63422](https://github.com/Auditware/AuditVault/blob/main/findings/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr.md)
- [Sherlock 2025-09-super-dca #1065](https://github.com/sherlock-audit/2025-09-super-dca-judging/issues/1065)
- Fix: Super-DCA-Tech/super-dca-gauge#41
