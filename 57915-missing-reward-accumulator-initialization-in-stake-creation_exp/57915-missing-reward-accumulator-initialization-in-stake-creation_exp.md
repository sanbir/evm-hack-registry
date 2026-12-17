# DIA — a new stake is paid every reward the pool ever accrued

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/data/uninitialized

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57915-missing-reward-accumulator-initialization-in-stake-creation_exp.sol](test/57915-missing-reward-accumulator-initialization-in-stake-creation_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57915-missing-reward-accumulator-initialization-in-stake-creation.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a new stake withdraws **1,000 WDIA** of rewards accrued before it existed |
| **Protocol** | DIA `DIAWhitelistedStaking` / `DIAStakingCommons` |
| **Vulnerable code** | `stakerDelta = rewardAccumulator - currentStore.rewardAccumulator` |
| **Bug class** | Stake creation leaves the user index at 0 |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57915 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#3-missing-reward-accumulator-initialization-in-stake-creation) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57915-missing-reward-accumulator-initialization-in-stake-creation.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`_internalStakeForAddress` records principal and never copies `rewardAccumulator` into the new store. The global index is already **1,000**. The user's stored index stays **0**.

`claim` computes `stakerDelta = 1000 - 0` and pays `(1000 * 10000 ether) / 10000 = 1000 ether`. The principal round-trips. Net theft is **1,000 WDIA**. `rewardLastUpdateTime` is this block, so the update inside the claim adds nothing. `run()` does not warp.

## The vulnerable code

```solidity
// stake() does not set newStore.rewardAccumulator
_updateRewardAccumulator();
// @> VULN: stakerDelta = rewardAccumulator - currentStore.rewardAccumulator
stakerDelta = rewardAccumulator - currentStore.rewardAccumulator;
stakerReward = (stakerDelta * currentStore.principal) / 10000;
```

The report quotes that subtraction. Because the store field was never written, it is 0 and the delta is the whole historical index.

## Root cause

The index is a cumulative rate. A late staker must start at the current index so they only earn what accrues after they arrive. The stake path skips that write.

## Preconditions

- `rewardAccumulator` is already 1,000 from earlier accrual.
- The new stake's stored index is the zero default.
- Principal is 10,000 ether, so the payout is `1000 * principal / 10000 = 1000 ether`.
- The contract holds that 1,000 WDIA.

## Attack walkthrough

1. Stake 10,000 against a global index of 1,000. The store index stays 0.
2. Claim. Delta is 1,000. The transfer is 1,000 WDIA.
3. Unstake the 10,000 principal.
4. The caller's balance is 1,000 higher than it started. The reward pool is empty.

Control: `stake` sets `newStore.rewardAccumulator = rewardAccumulator`. The same claim pays 0 and the 1,000 stays in the contract.

## Diagrams

```mermaid
flowchart TD
  A["Global index is already 1000"] --> B["New store index stays 0"]
  B --> C["Delta is 1000 minus 0"]
  C --> D["Claim pays 1000 WDIA"]
  D --> E["Principal comes back too"]
```

## Impact

Anyone who stakes after rewards have accrued is paid those historical rewards. Here that is **1,000 WDIA** on a single 10,000 stake, taken from the reward balance other stakers were owed.

## Remediation

On stake creation set both `rewardAccumulator` and `initialRewardAccumulator` to the current global index, and compute rewards from the difference.

## Fix

**Start each new stake at the current global reward index.** `stake()` writes the current
`rewardAccumulator` into the new store, and accrues that index only when a full day has elapsed.
A stake inside a partial day leaves `rewardLastUpdateTime` where it is. The storage layout, the
interface, `claim` and `unstakePrincipal` are as before. The guarded accrue is the one in
[lumina-staking a29131c](https://github.com/diadata-org/lumina-staking/blob/a29131c47dbe17dfd3a04f1b9bc5b6ad8e65ed26/contracts/DIAStakingCommons.sol).

```diff
-    /// @dev `_internalStakeForAddress` never writes `newStore.rewardAccumulator`.
+    /// @dev FIX: start the new store at the global index, accruing only on a full day.
     function stake(uint256 amount) external virtual returns (uint256 index) {
+        uint256 daysElapsed = (block.timestamp - rewardLastUpdateTime) / SECONDS_IN_A_DAY;
+        if (daysElapsed > 0) { // FIX: a partial day must not move the clock
+            rewardAccumulator += rewardRatePerDay * daysElapsed;
+            rewardLastUpdateTime = block.timestamp;
+        }
         STAKING_TOKEN.transferFrom(msg.sender, address(this), amount);
         stakingIndex++;
         StakingStore storage newStore = stakingStores[stakingIndex];
         newStore.principal = amount;
         newStore.principalUnstaker = msg.sender;
+        newStore.rewardAccumulator = rewardAccumulator; // FIX: the user index starts at the global index
         return stakingIndex;
     }
```

**Why it stops the exploit.** The theft needs the new store's index to be 0, so that
`stakerDelta = rewardAccumulator - currentStore.rewardAccumulator` is the whole historical 1,000.
With the fix the store starts at 1,000, the delta is 0 and the claim pays 0 WDIA. The principal
still comes back, so the staker ends where it started. The run's check that it claimed 1,000
(`require(claimed == STOLEN)`) reverts with `claimed 1000 historical`, the run is rolled back and
the pool keeps its 1,000 WDIA. When a full day has elapsed, `stake()` accrues it first: a staker
who joins two days after the last update starts at index 1,200, not at the stale 1,000. A stake
12 hours into an open day adds nothing and does not move the clock, so the first staker still
claims that day (100 WDIA on a 10,000 principal).

**Provenance.** MixBytes marks the finding fixed in
[a29131c](https://github.com/diadata-org/lumina-staking/commit/a29131c47dbe17dfd3a04f1b9bc5b6ad8e65ed26).
That commit itself only removes a test; the fix is in the code at that commit. Compared with the
audited
[dfd0bb6](https://github.com/diadata-org/lumina-staking/blob/dfd0bb6dc60735ed6983ee2aa4b10c7fac875ff6/contracts/DIAWhitelistedStaking.sol),
`stake()` and `stakeForAddress()` call `_updateRewardAccumulator()` and pass `rewardAccumulator` to
`_internalStakeForAddress`, which sets `newStore.rewardAccumulator` and
`newStore.initialRewardAccumulator` to it. The patch applies those two steps to the PoC's
`stake()`. `initialRewardAccumulator` only feeds the `getTotalRewards` views, which this model
does not have, so it is not added. The shipped updater returns immediately unless a full day has
elapsed. The patch uses that guard on `stake()` and does not call this model's helper, which
would rewrite `rewardLastUpdateTime` on a partial day. `claim()` is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57915-missing-reward-accumulator-initialization-in-stake-creation.sol](patch/src/test/57915-missing-reward-accumulator-initialization-in-stake-creation.sol);
[test/57915-missing-reward-accumulator-initialization-in-stake-creation_patch.sol](test/57915-missing-reward-accumulator-initialization-in-stake-creation_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_new_stake_claims_the_historical_index` (control, original code) | PASS: the new stake claims 1,000 WDIA, net profit 1,000, pool emptied |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `claimed 1000 historical`; pool keeps 1,000 WDIA; the same calls made directly store index 1,000 and claim 0 |
| `test_patched_stakersEarnOnlyWhileStaked` (functionality) | PASS: at 100 per day, an early staker earns 300 WDIA over 3 days, a staker joining after 2 days starts at index 1,200 and earns 100; a stake at +12h leaves the clock, and the first staker still claims 100 WDIA at +24h |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed staking contract. "Go to the fix" stops on the line in `stake()` that
writes the global index into the new store.

## Sources

- [AuditVault finding 57915](https://github.com/Auditware/AuditVault/blob/main/findings/57915-missing-reward-accumulator-initialization-in-stake-creation.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#3-missing-reward-accumulator-initialization-in-stake-creation)
- [DIAWhitelistedStaking.sol at dfd0bb6](https://github.com/diadata-org/lumina-staking/blob/dfd0bb6dc60735ed6983ee2aa4b10c7fac875ff6/contracts/DIAWhitelistedStaking.sol)

### Taxonomy

- `vuln/logic/reward-calculation` · `vuln/data/uninitialized`
