# DIA — paidOutReward makes the next unstake revert, and 10000 stays locked

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/dos/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri_exp.sol](test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the second unstake reverts and **10,000 WDIA** of principal stays locked |
| **Protocol** | DIA `DIAWhitelistedStaking` |
| **Vulnerable code** | `rewardToSend = currentStore.reward - currentStore.paidOutReward` |
| **Bug class** | Reward is zeroed and paidOutReward is not |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57913 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#1-paidoutreward-subtraction-may-lead-to-unstake-and-unstakeprincipal-functions-reverting) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

A 10,000 stake that has already run 10 days at 100 bps has a reward of **1,000**. The first `unstake` pays that 1,000, sets `reward` to 0, and leaves `paidOutReward` at 1,000.

The user requests unstake again in the same block. The new window is 0 days, so the next reward is 0. `unstakePrincipal` computes `0 - 1000` and Solidity 0.8 reverts. The **10,000** principal never moves.

The 10 days are stored timestamps, `1` and `1 + 10 days`. `run()` does not warp.

## The vulnerable code

```solidity
updateReward(stakingStoreIndex);
// @> VULN: rewardToSend = currentStore.reward - currentStore.paidOutReward underflows
uint256 rewardToSend = currentStore.reward - currentStore.paidOutReward;
```

The first `unstake` is the line the report describes: it zeros `currentStore.reward` after adding the payout to `paidOutReward`, and it does not clear `paidOutReward`.

## Root cause

`paidOutReward` is a lifetime accumulator. `reward` is reset to 0 on every claim. The next short window cannot catch up to the accumulator, so the subtraction underflows and both `unstake` and `unstakePrincipal` revert.

## Preconditions

- Rate is 100, meaning 1 percent per day.
- The stored interval is 10 full days, so the first reward is 1,000.
- The user claims once, then requests unstake again before another full day accrues.

## Attack walkthrough

1. Put 11,000 WDIA on the staking contract and record a 10,000 stake.
2. First `unstake` pays 1,000, zeros `reward`, and leaves `paidOutReward` at 1,000.
3. `requestUnstake` sets the request time to this block. A fresh calculation is 0.
4. `unstakePrincipal` reverts on `0 - 1000`.
5. The contract still holds 10,000 WDIA. The user holds only the first 1,000.

Control: the second call pays principal from `getRewardForStakingStore` and does not subtract the stale `paidOutReward`. The user receives the 10,000 and the contract balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["Claim pays 1000 and zeros reward"] --> B["paidOutReward stays 1000"]
  B --> C["Next window is 0 days"]
  C --> D["0 minus 1000 reverts"]
  D --> E["10000 WDIA stays locked"]
```

## Impact

The staker cannot withdraw the remaining **10,000 WDIA**. The report notes they also cannot wait for a larger reward: a second request is refused while the first request is still open, and fulfilling that request is what reverts.

## Remediation

Pay `getRewardForStakingStore` minus what was already paid only when the new total is greater. When `reward` is zeroed, do not keep a `paidOutReward` that the next zero reward cannot cover.

## Fix

**Pay the current window's reward instead of subtracting the lifetime paidOutReward.**
`unstake` and `unstakePrincipal` now pay `getRewardForStakingStore(i)` and only add it to
`paidOutReward`. Every claim restarts the reward window (`stakingStartTime = block.timestamp`),
so that value is exactly the unpaid reward. Two lines change; the struct, storage layout and
interface do not (`reward` stays, as a cache that `updateReward` still writes but no payout reads).
This is the line DIA shipped in [lumina-staking commit 55c624a](https://github.com/diadata-org/lumina-staking/commit/55c624ac83c6453faa62b4b01a07f17a3f104391).

```diff
     function unstake(uint256 stakingStoreIndex) external {
         StakingStore storage currentStore = stakingStores[stakingStoreIndex];
         updateReward(stakingStoreIndex);
-        uint256 rewardToSend = currentStore.reward - currentStore.paidOutReward;
+        uint256 rewardToSend = getRewardForStakingStore(stakingStoreIndex); // FIX: pay this window's reward, not reward - paidOutReward
         currentStore.paidOutReward += rewardToSend;
         currentStore.reward = 0;
         currentStore.stakingStartTime = uint64(block.timestamp);
 
     function unstakePrincipal(uint256 stakingStoreIndex) external virtual {
         StakingStore storage currentStore = stakingStores[stakingStoreIndex];
         updateReward(stakingStoreIndex);
-        // @> VULN: rewardToSend = currentStore.reward - currentStore.paidOutReward underflows
-        uint256 rewardToSend = currentStore.reward - currentStore.paidOutReward;
+        // FIX: the window restarts at every claim, so its reward is all unpaid; paidOutReward is only a running total
+        uint256 rewardToSend = getRewardForStakingStore(stakingStoreIndex);
         currentStore.paidOutReward += rewardToSend;
         uint256 principalToSend = currentStore.principal;
         currentStore.principal = 0;
```

**Why it stops the exploit.** The lock needed `unstakePrincipal` to subtract the 1,000 already
paid from the new window's reward of 0. With the fix it pays that 0 and never subtracts the
running total, so it does not revert: the 10,000 principal goes back and the staking contract is
left with 0 WDIA. The PoC's `run()` requires the second call to revert, so on the patched code it
fails with `unstakePrincipal reverts` and the whole run is rolled back.

**Provenance.** MixBytes recommended computing `rewardToSend` from `getRewardForStakingStore` and
keeping `paidOutReward` only as an accumulator. The commit the report cites,
[d151d96](https://github.com/diadata-org/lumina-staking/commit/d151d961f34392c32817dff9f29b570a03b6116b),
removed the stored `reward` field but still computed `getRewardForStakingStore(i) - paidOutReward`
while resetting `stakingStartTime` on each claim, so by inspection it underflows the same way;
[55c624a](https://github.com/diadata-org/lumina-staking/commit/55c624ac83c6453faa62b4b01a07f17a3f104391)
then dropped the subtraction. The patch applies that line to both payout functions of this PoC's
contract. It does not remove the `reward` field or `updateReward` (that would change the layout),
and DIA's later rewrite to a global reward accumulator is not part of it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri.sol](patch/src/test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri.sol);
[test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri_patch.sol](test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_second_unstake_underflows_and_locks_principal` (control, original code) | PASS: `paidOutReward` 1,000, second call reverts, 10,000 WDIA locked, user holds 1,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `unstakePrincipal reverts`; replaying its steps, `unstakePrincipal` succeeds, the user holds 11,000 WDIA and the contract 0 |
| `test_patched_rewardsPaidOncePerWindow` (rewards still correct) | PASS: claims of 1,000 (10 days), 0 (same block), 500 (5 days), then principal + 300 (3 days); `paidOutReward` 1,800, contract emptied exactly |
| `test_patched_principalWithoutPriorClaim` | PASS: `unstakePrincipal` alone pays 10,000 + 1,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `rewardToSend` line in
`unstakePrincipal`, which now computes 0 instead of reverting.

## Sources

- [AuditVault finding 57913](https://github.com/Auditware/AuditVault/blob/main/findings/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#1-paidoutreward-subtraction-may-lead-to-unstake-and-unstakeprincipal-functions-reverting)
- [DIAWhitelistedStaking.sol at 50b70919](https://github.com/diadata-org/lumina-staking/blob/50b709199461ae48e3186d5a04cd22eff39ebcf5/contracts/DIAWhitelistedStaking.sol)

### Taxonomy

- `vuln/arithmetic/underflow` · `vuln/dos/frozen-funds`
