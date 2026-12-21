# Surge — [H-03] Unstake causes all users to lose their rewards

> **Vulnerability classes:** reward-calculation · reward-theft · reward-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/55142-…_exp.sol](test/55142-unstake-causes-all-users-to-lose-rewards_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55142-unstake-causes-all-users-to-lose-rewards.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/shieldify` · `severity/high` · genome: `reward-calculation` · `reward-theft` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a single unstake zeroes the cycle's total reward-pool shares; all users lose rewards |
| **Protocol** | Surge — `StakingVault._unstake` |
| **Vulnerable code** | `shares = _rewardPoolShares[poolId][cycleId]` then `-= shares` (subtracts the total) |
| **Bug class** | Wrong variable — total vs personal shares |
| **Finding** | Shieldify Security — Surge · #55142 |
| **Report** | [Surge-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55142-unstake-causes-all-users-to-lose-rewards.md) |
| **Fix** | Subtract the unstaking user's personal share amount only |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. User and attacker each stake 1000 into cycle 1 (total shares = 2000).
2. Rewards are injected for the cycle.
3. Attacker unstakes; `_unstake` reads **total** pool shares and subtracts that from itself → 0.
4. User's `claimRewardsToOwed` sees total = 0 and pays nothing. Rewards wiped for everyone.

## Vulnerable code

```solidity
function _unstake(address user) internal {
    uint256 shares = rewardPoolShares[poolId][cycleId]; // @> VULN: total, not user
    // FIX: uint256 shares = userShares[user][poolId];
    rewardPoolShares[poolId][cycleId] -= shares; // zeroes the cycle
}
```

## Diagrams

```mermaid
flowchart TD
  A["User + attacker stake 1000 each"] --> B["rewardPoolShares cycle1 = 2000"]
  B --> C["Attacker unstake"]
  C --> D["shares = total 2000"]
  D --> E["total -= 2000 → 0"]
  E --> F["User claimRewards"]
  F --> G{"total == 0?"}
  G -->|yes| H["reward = 0 for all users"]
```

## Impact

Any unstake permanently destroys reward accounting for the affected cycle(s); remaining stakers cannot claim their fair share.

## Fix

**Subtract only the unstaking user's shares.** `_unstake` assigns `shares` from `userShares[user][poolId]` and subtracts that from `rewardPoolShares[poolId][cycleId]`. Storage layout and the external interface are unchanged.

```diff
     function unstake(address user) external {
         _unstake(user);
     }

-    /// @dev Vulnerable _unstake (StakingVault.sol): subtracts TOTAL pool shares.
+    /// @dev _unstake subtracts only this user's shares from the cycle total.
     function _unstake(address user) internal {
         uint256 poolId = POOL_ID;
         uint256 cycleId = userCycle[user][poolId];
         uint256 personal = userShares[user][poolId];
         require(personal > 0, "nothing staked");

-        // BUG: reads TOTAL pool shares, not the user's personal amount.
-        uint256 shares = rewardPoolShares[poolId][cycleId]; // @> VULN: total pool shares, not user shares
-        // FIX: uint256 shares = userShares[user][poolId];
-        rewardPoolShares[poolId][cycleId] -= shares; // zeroes the entire cycle
+        // Subtract only the shares this user is unstaking, not the cycle total.
+        uint256 shares = userShares[user][poolId];
+        rewardPoolShares[poolId][cycleId] -= shares;

         uint256 principal = stakedAmount[user];
         stakedAmount[user] = 0;
```

**Why it stops the exploit.** The run stakes 1000 for the user and 1000 for the attacker, injects 2000 reward units, then unstakes. `shares` is now 1000, so the cycle total goes from 2000 to 1000. `run()` still requires that total to be 0 and reverts with `pool shares should be zeroed`; the stake is rolled back. The same steps without that check leave cycle shares at 1000, return the attacker's 1000 principal, and `claimRewardsToOwed` pays the user 2000 (`2000 * 1000 / 1000`).

**Provenance.** Shieldify's recommendation for H-03: reduce the cycle total only by the shares being unstaked ([Surge Security Review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md)). The report marks the finding Fixed, but the repository link is empty and the fixes-review commit is N/A, so this is that recommendation on the reduced vault. AuditVault's sample reads `_userShares`; this file's field is `userShares`.

**Verified with Foundry.** The patched copy is [patch/src/test/55142-unstake-causes-all-users-to-lose-rewards.sol](patch/src/test/55142-unstake-causes-all-users-to-lose-rewards.sol). [test/55142-unstake-causes-all-users-to-lose-rewards_patch.sol](test/55142-unstake-causes-all-users-to-lose-rewards_patch.sol) runs the same `Exploit` against it. The original [test/55142-unstake-causes-all-users-to-lose-rewards_exp.sol](test/55142-unstake-causes-all-users-to-lose-rewards_exp.sol) is the control.

```bash
cd 55142-unstake-causes-all-users-to-lose-rewards_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: shares before unstake 2000, after unstake 0, user reward 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `pool shares should be zeroed`; replay leaves cycle shares at 1000 and pays the user 2000 |
| `test_patched_claimAndUnstakeKeepRemainingShares` (functionality) | PASS: each claim is 1000 while both are staked; one unstake leaves cycle shares at 1000 and the other user's owed reward at 1000; principal 1000 is returned |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on the line that reads `userShares[user][poolId]`.

## Sources

- [AuditVault #55142](https://github.com/Auditware/AuditVault/blob/main/findings/55142-unstake-causes-all-users-to-lose-rewards.md)
- [Shieldify Surge Security Review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md)
- Reduced `StakingVault._unstake` from the finding
