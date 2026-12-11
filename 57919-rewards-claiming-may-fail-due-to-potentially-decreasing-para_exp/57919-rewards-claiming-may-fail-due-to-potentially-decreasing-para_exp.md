# DIA — a partial unstake makes the next unstake revert, and 5000 stays locked

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para_exp.sol](test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the second unstake reverts and **5,000 WDIA** of principal stays locked |
| **Protocol** | DIA `DIAWhitelistedStaking` |
| **Vulnerable code** | `assert(reward >= currentStore.reward)` |
| **Bug class** | Reward is recomputed from a smaller principal and compared to the old stored value |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57919 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#2-rewards-claiming-may-fail-due-to-potentially-decreasing-parameters-used-in-calculation) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para.md) |
| **Status** | Triggered by a partial principal unstake, not by an admin rate change. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`getRewardForStakingStore` is `(rewardRatePerDay * passedDays * principal) / 10000`. `updateReward` asserts that this value is at least the reward already stored.

A stake of **10,000** that has already run **10 days** at **100** bps per day has a stored reward of **1,000**. `unstakePrincipal` of **5,000** pays that reward, cuts the principal in half, and does not clear `reward`. The next `unstakePrincipal` calls `updateReward`, the new calculation is **0**, and `assert(0 >= 1000)` reverts.

**5,000 WDIA** remains in the staking contract. The user was paid the first half plus the 1,000 reward and cannot take the rest.

The 10 days are two stored timestamps, `1` and `1 + 10 days`. `run()` does not warp.

## The vulnerable code

```solidity
function getRewardForStakingStore(uint256 stakingStoreIndex) public view returns (uint256) {
    // passedDays from the stored start and the stored request time
    return (rewardRatePerDay * passedDays * currentStore.principal) / 10000;
}

function updateReward(uint256 stakingStoreIndex) public {
    uint256 reward = getRewardForStakingStore(stakingStoreIndex);
    // @> VULN: a smaller principal makes this reward fall below currentStore.reward
    assert(reward >= currentStore.reward);
    currentStore.reward = reward;
}
```

Both lines are the ones the report quotes.

## Root cause

The stored reward was computed on the old principal. Partial unstake reduces `principal` and leaves `reward` in place. The next claim runs the same formula on the new principal, gets a smaller number, and the assert treats that as a failure instead of as a new accrual.

## Preconditions

- Rate is 100, meaning 1% per day in basis points.
- The stake's stored interval is 10 full days, so the first reward is 1,000.
- The user unstakes 5,000 of a 10,000 principal, then tries to unstake the rest.

## Attack walkthrough

1. Put 11,000 WDIA on the staking contract and record a 10,000 stake.
2. First `unstakePrincipal(5000)` stores reward 1,000, pays 6,000, and leaves principal at 5,000.
3. `reward` is still 1,000. The start time is now this block, so a fresh calculation is 0.
4. Second `unstakePrincipal(5000)` reverts inside the assert.
5. The contract still holds 5,000 WDIA.

Control: the unstake pays from `getRewardForStakingStore` and does not assert against the old stored reward. The second call pays the remaining 5,000 and the contract balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["Stake 10000 for 10 days"] --> B["First unstake stores reward 1000"]
  B --> C["Principal falls to 5000 and reward is kept"]
  C --> D["Next formula result is 0"]
  D --> E["assert 0 is at least 1000 reverts"]
  E --> F["5000 WDIA stays in the contract"]
```

## Impact

The staker cannot withdraw the remaining **5,000 WDIA**. The same assert blocks a later reward claim. The trigger here is the user's own partial unstake, which the report lists as one of the two ways the inputs of the formula decrease.

## Remediation

Do not assert the new accrual against the previously stored reward. Pay `getRewardForStakingStore` minus what was already paid, and clear or replace the stored reward when the principal changes.

## Fix

**Pay the reward straight from the formula instead of asserting it against the stored reward.**
`updateReward` and its `assert(reward >= currentStore.reward)` are removed. `unstakePrincipal`
pays `getRewardForStakingStore`, computed before the principal is reduced; `stakingStartTime` is
reset on every payout, so the formula already counts only the days since the last one. The
struct, the storage layout and the other functions are unchanged; `reward` now only records the
last payout and is never compared again.

```diff
-    function updateReward(uint256 stakingStoreIndex) public {
-        StakingStore storage currentStore = stakingStores[stakingStoreIndex];
-        uint256 reward = getRewardForStakingStore(stakingStoreIndex);
-        // @> VULN: a smaller principal makes this reward fall below currentStore.reward
-        assert(reward >= currentStore.reward);
-        currentStore.reward = reward;
-    }
-
-    /// Partial principal unstake. Pays `amount` and the stored reward, then leaves `reward` in place.
+    /// Partial principal unstake. Pays `amount` and the reward accrued since the last payout.
     function unstakePrincipal(uint256 stakingStoreIndex, uint256 amount) external virtual {
         StakingStore storage currentStore = stakingStores[stakingStoreIndex];
-        updateReward(stakingStoreIndex);
+        // FIX: no updateReward, no assert against the stored reward. The formula already counts
+        // only the days since the last payout (stakingStartTime is reset below), so pay it as is,
+        // on the principal that earned it.
+        uint256 rewardToSend = getRewardForStakingStore(stakingStoreIndex);
+        currentStore.reward = rewardToSend; // record of the last payout; never compared again
         currentStore.principal = currentStore.principal - amount;
-        uint256 rewardToSend = currentStore.reward - currentStore.paidOutReward;
         currentStore.paidOutReward += rewardToSend;
         currentStore.stakingStartTime = uint64(block.timestamp);
         currentStore.unstakingRequestTime = 0;
```

**Why it stops the exploit.** The lock came from the second `unstakePrincipal` comparing a fresh
reward of 0 (5,000 principal, no full day since the reset) with the 1,000 stored by the first
call. With the fix the first call pays the same 5,000 plus the 1,000 reward, and the second call
pays the formula's 0 with the remaining 5,000 instead of reverting. The staking contract is left
with 0 WDIA and the user has all 11,000. The PoC's `run()` requires the second unstake to have
reverted, so on the patched code it reverts with `second unstake reverts` and is rolled back.
Without the assert, a lower `rewardRatePerDay` (the report's other trigger) cannot block a claim
either.

**Provenance.** MixBytes recommended removing the `reward`/`paidOutReward` accounting and the
assert and paying from `getRewardForStakingStore`. DIA answered that the issue was fixed together
with Critical-1; the commit it gives for that one,
[d151d961](https://github.com/diadata-org/lumina-staking/commit/d151d961f34392c32817dff9f29b570a03b6116b),
deletes `updateReward` and the assert and sets `rewardToSend` from `getRewardForStakingStore`.
That commit still subtracts the cumulative `paidOutReward` and reads the reward after the
principal decrease; with `stakingStartTime` reset on each payout, that subtraction underflows
whenever the reward accrued since the reset is below the total already paid. The patch therefore pays the formula value as the auditors recommended, computed
before the decrease, and keeps `paidOutReward` as an accumulator. DIA later replaced the payout
logic with a global reward accumulator (re-audit commit
[dfd0bb6d](https://github.com/diadata-org/lumina-staking/commit/dfd0bb6dc60735ed6983ee2aa4b10c7fac875ff6));
that redesign is not ported here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para.sol](patch/src/test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para.sol);
[test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para_patch.sol](test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_second_unstake_reverts_and_locks_half` (control, original code) | PASS: second unstake reverts, 5,000 WDIA locked, user got 6,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `second unstake reverts`; the same calls replayed pay 6,000 then 5,000, staking holds 0, user has 11,000 |
| `test_patched_rewardsAccrueAfterPartialUnstake` (functionality) | PASS: 1,000 for the first 10 days, 250 for 5 more days on 5,000, 10 for 1 day on 1,000; all principal returned |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed staking contract. "Go to the fix" stops on the second unstake's
reward line, which now pays 0 instead of asserting.

## Sources

- [AuditVault finding 57919](https://github.com/Auditware/AuditVault/blob/main/findings/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#2-rewards-claiming-may-fail-due-to-potentially-decreasing-parameters-used-in-calculation)
- [DIAWhitelistedStaking.sol at 50b70919](https://github.com/diadata-org/lumina-staking/blob/50b709199461ae48e3186d5a04cd22eff39ebcf5/contracts/DIAWhitelistedStaking.sol)

### Taxonomy

- `vuln/dos/frozen-funds` · `vuln/logic/wrong-condition`
