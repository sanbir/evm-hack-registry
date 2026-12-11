# DIA — unstake pays the live rate for days that accrued at the old rate

> **Vulnerability classes:** vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt_exp.sol](test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a 10-day window that earned **1,000** is paid **10,000 WDIA** |
| **Protocol** | DIA `DIAWhitelistedStaking` |
| **Vulnerable code** | `(rewardRatePerDay * passedDays * principal) / 10000` |
| **Bug class** | The current rate is applied to the whole stored window |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57921 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#4-incorrect-reward-calculation-when-reward-rate-changes) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`getRewardForStakingStore` multiplies `passedDays` by whatever `rewardRatePerDay` is **now**. It does not remember the rate that was in force between `stakingStartTime` and the unstake request.

This stake's stored window is 10 days. That window accrued at **100** bps, which is **1,000 WDIA** on a 10,000 principal. The live rate is already **1,000**. The quote is `(1000 * 10 * 10000 ether) / 10000 = 10000 ether`. Unstake pays the whole **10,000** and empties a pool that was funded for the larger number. The overpayment is **9,000 WDIA**.

The 10 days are stored timestamps. `run()` does not warp. The rate change is prior state: the live rate is already the new one when the user unstakes.

## The vulnerable code

```solidity
uint256 passedDays = passedSeconds / (24 * 60 * 60);
// @> VULN: (rewardRatePerDay * passedDays * principal) / 10000 uses the live rate
return (rewardRatePerDay * passedDays * currentStore.principal) / 10000;
```

Two identical stakes unstaked on either side of a rate change receive different amounts. The report's fix is an accumulator updated before the rate changes.

## Root cause

The formula has one rate and one window. After `updateRewardRatePerDay` the old rate is gone, so every day in the window is repriced.

## Preconditions

- Principal is 10,000 and the stored window is 10 days.
- The rate during that window was 100. The live rate is 1,000.
- The reward pool holds 10,000 WDIA.

## Attack walkthrough

1. Open the 10-day stake.
2. Quote at the live rate. The quote is 10,000.
3. Unstake. The pool pays 10,000.
4. The same window at rate 100 is 1,000. The difference is 9,000 taken from the pool.

Control: the quote multiplies by the stored old rate. Unstake pays 1,000 and 9,000 stays in the contract.

## Diagrams

```mermaid
flowchart TD
  A["10 days accrued at rate 100"] --> B["Live rate is already 1000"]
  B --> C["Formula uses the live rate"]
  C --> D["Unstake pays 10000"]
  D --> E["9000 more than the window earned"]
```

## Impact

The staker receives **10,000 WDIA** for a window that earned **1,000**. The extra **9,000** is reward inventory that belonged to the rate actually in force. A later decrease of the rate underpays the same window by the same mechanism.

## Remediation

Keep an accumulator of reward per unit of stake and update it before `rewardRatePerDay` changes. Pay `principal * (globalIndex - userIndex)`.

## Fix

**Price each staking day at the rate in force that day with a reward accumulator.** The staking
contract gains `rewardAccumulator` (the sum of the daily rates in force) and
`rewardLastUpdateTime`; the rate-change step adds the outgoing rate's days to the accumulator
before switching `rewardRatePerDay`. Each stake stores the accumulator at its start, and
`getRewardForStakingStore` pays `(accumulator growth * principal) / 10000` instead of the live
rate times the whole window. This is the fix DIA shipped
([lumina-staking commit a29131c](https://github.com/diadata-org/lumina-staking/commit/a29131c47dbe17dfd3a04f1b9bc5b6ad8e65ed26)).
The existing state variables keep their slots and the existing functions their signatures; the new
state is appended, each stake record gains one field (which the `stakingStores` getter now also
returns), and the exploit is unchanged.

```diff
         uint256 principal;
         uint64 stakingStartTime;
         uint64 unstakingRequestTime;
+        uint256 rewardAccumulator; // FIX: the global accumulator at stakingStartTime
     }
 
     uint256 public rewardRatePerDay;
     uint256 public oldRewardRate;
     StakeToken public STAKING_TOKEN;
     StakingStore[] public stakingStores;
+    uint256 public rewardAccumulator; // FIX: sum of the daily rates in force since time 1
+    uint256 public rewardLastUpdateTime = 1; // FIX: when rewardAccumulator was last brought up to date
 
     constructor(StakeToken token_, uint256 newRate_, uint256 oldRate_) {
         STAKING_TOKEN = token_;
-        rewardRatePerDay = newRate_;
+        rewardRatePerDay = oldRate_; // FIX: the stored window ran at the old rate,
+        _updateRewardRatePerDay(newRate_, 1 + 10 days); // FIX: then the rate changed as it closed
         oldRewardRate = oldRate_;
     }
 
+    // FIX: DIA's updateRewardRatePerDay: accrue the outgoing rate into the accumulator
+    // before switching. The model has no clock (run() does not warp), so the time is passed in.
+    function _updateRewardRatePerDay(uint256 newRewardRate, uint256 at) internal {
+        uint256 daysElapsed = (at - rewardLastUpdateTime) / (24 * 60 * 60);
+        rewardAccumulator += rewardRatePerDay * daysElapsed;
+        rewardLastUpdateTime = at;
+        rewardRatePerDay = newRewardRate;
+    }
+
+    // FIX: DIA's _getCurrentRewardAccumulator, evaluated at time t (t >= rewardLastUpdateTime)
+    function _rewardAccumulatorAt(uint256 t) internal view returns (uint256) {
+        return rewardAccumulator + rewardRatePerDay * ((t - rewardLastUpdateTime) / (24 * 60 * 60));
+    }
+
     function openStake(uint256 amount) external returns (uint256 index) {
         stakingStores.push(
             StakingStore({
                 principal: amount,
                 stakingStartTime: 1,
-                unstakingRequestTime: uint64(1 + 10 days)
+                unstakingRequestTime: uint64(1 + 10 days),
+                rewardAccumulator: 0 // FIX: the accumulator at time 1, before any day accrued
             })
         );
         return stakingStores.length - 1;
     }
 
     function getRewardForStakingStore(uint256 stakingStoreIndex) public view virtual returns (uint256) {
         StakingStore storage currentStore = stakingStores[stakingStoreIndex];
-        uint256 passedSeconds = currentStore.unstakingRequestTime - currentStore.stakingStartTime;
-        uint256 passedDays = passedSeconds / (24 * 60 * 60);
-        // @> VULN: (rewardRatePerDay * passedDays * principal) / 10000 uses the live rate
-        return (rewardRatePerDay * passedDays * currentStore.principal) / 10000;
+        // FIX: the accumulator's growth over the window prices each day at the rate in force that day
+        uint256 stakerDelta = _rewardAccumulatorAt(currentStore.unstakingRequestTime) - currentStore.rewardAccumulator;
+        // FIX: (stakerDelta * principal) / 10000, as in DIA's fixed _getRewardForStakingStore
+        return (stakerDelta * currentStore.principal) / 10000;
     }
```

**Why it stops the exploit.** The attack relies on the live rate of 1,000 repricing the 10 days
that ran at 100. In the patched contract the rate change first adds those 10 days at 100 to the
accumulator (1,000), and the stake's snapshot at its start is 0, so the quote is
`(1000 * 10000 ether) / 10000 = 1000 ether`, not 10,000. `unstake` pays the same 1,000, and
`run()`'s own check that the live rate quoted 10,000 reverts with `live rate quotes 10000`: the
whole run is rolled back and the pool keeps all 10,000 WDIA.

**Provenance.** MixBytes (High 4) recommended a Compound-style global index updated before every
rate change. DIA's response was a `rewardAccumulator` with `rewardLastUpdateTime`, to which
`updateRewardRatePerDay` adds the outgoing rate's elapsed days when the rate is switched, a per-stake `rewardAccumulator` snapshot,
and `reward = (rewardAccumulator - store.rewardAccumulator) * principal / 10000` (commit a29131c,
which also fixed Critical 3, the missing per-stake snapshot). The PoC has no clock and its
constructor stands for the history (the old rate for the stored window, then the change), so
the patched constructor plays that history through DIA's rate-change step with the change time
passed in, and `openStake` stores the accumulator at the model's start time 1, which is 0. DIA's
claim/`requestUnstake` bookkeeping and its later partial-day changes (High 1 and High 6) are
not part of this PoC and are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt.sol](patch/src/test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt.sol);
[test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt_patch.sol](test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_live_rate_is_applied_to_the_old_window` (control, original code) | PASS: quote 10,000, paid 10,000, reward pool emptied |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `live rate quotes 10000`; pool keeps 10,000 WDIA; the window is quoted 1,000 |
| `test_patched_unstakePaysTheRateInForce` (functionality) | PASS: after the increase to 1,000, unstake pays 1,000 and 9,000 stays in the pool |
| `test_patched_rateDecreaseAndUnchangedRate` (functionality) | PASS: after a decrease from 1,000 to 100 the window is paid 10,000, not underpaid at 100; with no change it is paid 1,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed staking contract. "Go to the fix" stops on the reward computed from
the accumulator, which now returns 1,000.

## Sources

- [AuditVault finding 57921](https://github.com/Auditware/AuditVault/blob/main/findings/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#4-incorrect-reward-calculation-when-reward-rate-changes)
- [DIAWhitelistedStaking.sol at 50b70919](https://github.com/diadata-org/lumina-staking/blob/50b709199461ae48e3186d5a04cd22eff39ebcf5/contracts/DIAWhitelistedStaking.sol)

### Taxonomy

- `vuln/logic/reward-calculation` · `vuln/logic/incorrect-calculation`
