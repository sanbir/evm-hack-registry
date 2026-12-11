# RAAC BaseGauge: an unstaked veRAAC holder takes 1000 RWD

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57156-basegauge-users-can-claim-rewards-without-staking-codehawks.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 RWD paid to an account whose staked balance is 0 |
| **Vulnerable contract** | `BaseGauge.earned` |
| **Attacker EOA** | `0x0dc632da5faaae489f4efa12c2f27963d12c0ef9` (the ve holder) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reward weight is the veRAAC balance, not the staked balance |

## TL;DR

`earned` multiplies `getUserWeight` by the reward-per-token delta. `getUserWeight` returns the veRAAC balance and does not look at `balances[account]`. A second account stakes 1000 STK, which is what makes rewards accrue. The caller holds 1000 veRAAC and 0 STK, previews 1000 RWD, and `getReward` transfers all of it. The staker receives 0. The control returns 0 when stake is 0 and pays the 1000 RWD to the staker.

## Background

CodeHawks contest 2025-02-raac, Core Contracts, reported by 0xswahili. The gauge is supposed to pay accounts that staked. The published `earned` body uses `getUserWeight`, and that weight is derived from `veToken.balanceOf`. The recommended fix returns 0 when `_balances[account]` is 0 and otherwise multiplies by the staked balance.

## The vulnerable code

```solidity
function earned(address account) public view virtual returns (uint256) {
    // @> VULN: weight is the veRAAC balance, so an account with zero stake is still paid
    return (getUserWeight(account) * (getRewardPerToken() - userStates[account].rewardPerTokenPaid) / 1e18)
        + userStates[account].rewards;
}
```

`getRewardPerToken` divides by `totalSupply`, the sum of staked balances. With `rewardRate` of 1000 RWD, one second, and 1000 STK staked, the per-token delta is 1e18. A ve balance of 1000 ether then earns 1000 RWD.

## Root cause

The paid weight and the balance that accrues the index are different variables. Stake creates the index. veRAAC collects it. `getReward` does not require a positive stake before it transfers.

## Preconditions

- Someone has staked, so `totalSupply` is not zero and `rewardPerToken` moves.
- The caller holds veRAAC and has never staked.
- The gauge holds the reward tokens it is about to pay.

## Attack walkthrough

1. The caller starts with 1000 veRAAC and a stake of 0.
2. A staker deposits 1000 STK. `totalSupply` becomes 1000 STK.
3. `earned` for the caller returns 1000 RWD.
4. `getReward` transfers 1000 RWD to the caller. The gauge balance is 0.
5. The staker's reward balance is still 0, and their 1000 STK is still staked.
6. The control pays 0 to a zero-stake ve holder and 1000 RWD to the staker.

## Diagrams

```mermaid
flowchart TD
    A["Caller holds veRAAC and zero stake"] --> B["Another account stakes 1000 STK"]
    B --> C["Reward per token accrues against totalSupply"]
    C --> D["VULN earned multiplies by the veRAAC balance"]
    D --> E["getReward transfers 1000 RWD to the unstaked caller"]
    E --> F["Staker receives 0"]
    C --> G["Control uses the staked balance"]
    G --> H["Control pays the 1000 RWD to the staker"]
```

## Impact

The account that supplied the stake loses the reward that accrued against it. Any veRAAC holder can repeat the claim whenever `totalSupply` is non-zero. In this run the whole 1000 RWD moves in one call.

## Remediation

Return 0 from `earned` when the staked balance is 0, and multiply by `balances[account]` instead of `getUserWeight(account)`.

## Fix

**Pay rewards on the staked balance, not the veRAAC balance.** `earned` multiplies the
reward-per-token delta by `balances[account]` instead of `getUserWeight(account)`. That is the
only change: the storage layout, the interface (`getUserWeight` is still there) and the rest of
the gauge are as before.

```diff
     function earned(address account) public view virtual returns (uint256) {
-        // @> VULN: weight is the veRAAC balance, so an account with zero stake is still paid
-        return (getUserWeight(account) * (getRewardPerToken() - userStates[account].rewardPerTokenPaid) / 1e18)
+        // FIX: weight is the staked balance, so an account with zero stake accrues nothing
+        return (balances[account] * (getRewardPerToken() - userStates[account].rewardPerTokenPaid) / 1e18)
             + userStates[account].rewards;
     }
```

**Why it stops the exploit.** The index still moves by 1e18 on the staker's 1000 STK, but the
caller's weight is now its stake, 0, not its 1000 veRAAC. `earned` returns 0 RWD, the run's
`require(owed == REWARD_AMOUNT, "preview")` reverts and nothing is claimed: the gauge keeps its
1000 RWD. Rebuilding the same state outside the reverted run, the ve holder's `getReward` pays 0
and the staker claims the full 1000 RWD.

**Provenance.** The submission's recommendation (CodeHawks 2025-02-raac,
[submission 3134](https://codehawks.cyfrin.io/c/2025-02-raac/s/3134)): multiply by
`_balances[account]`, and return 0 early when it is 0. No RAAC fix commit for `BaseGauge` was
found; RAAC's later bounty snapshot no longer contains the gauge contracts. The patch adopts the
multiplication and leaves out the early return. In RAAC's `BaseGauge`, `updateReward` stores
`state.rewards = earned(account)` before `withdraw` changes the balance, so with the early return
a staker who withdrew everything would have those stored rewards zeroed on the next update. With
the staked balance as the weight, a zero stake already earns 0 from the delta. The PoC's own
`BaseGaugeFixed` (used by the control test) keeps the early return; it is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57156-basegauge-users-can-claim-rewards-without-staking-codehawks.sol](patch/src/test/57156-basegauge-users-can-claim-rewards-without-staking-codehawks.sol);
[test/57156-basegauge-users-can-claim-rewards-without-staking-codehawks_patch.sol](test/57156-basegauge-users-can-claim-rewards-without-staking-codehawks_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unstaked_ve_holder_takes_rewards` (control, original code) | PASS: ve holder with 0 stake claims 1000 RWD, staker receives 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `preview`; gauge keeps 1000 RWD; ve holder's claim pays 0, staker claims 1000 RWD |
| `test_patched_stakersPaidProRata` (functionality) | PASS: stakes of 750 and 250 STK earn 750 and 250 RWD; 5000 veRAAC on top of a stake changes nothing; a second claim pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on `earned`, which now weighs the stake
and returns 0 for the caller.

## How to reproduce

```bash
cd 57156-basegauge-users-can-claim-rewards-without-staking-codehawks_exp
forge test -vv
```

`test_exploit_unstaked_ve_holder_takes_rewards` asserts the caller receives 1000 RWD with a stake of 0. `test_control_zero_stake_earns_zero_and_staker_is_paid` asserts the non-staker receives 0 and the staker receives 1000 RWD. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57156-basegauge-users-can-claim-rewards-without-staking-codehawks.md
- CodeHawks submission: https://codehawks.cyfrin.io/c/2025-02-raac/s/3134
