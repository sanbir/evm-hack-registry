# H-1: USDC rewards are never distributed if `_updateRewardsStates` is triggered too often

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst.md -->

**Protocol:** Symmio — Staking & Vesting (`SymmStaking`)
**Source:** Sherlock contest `2025-03-symm-io-stacking`, finding [#575](https://github.com/sherlock-audit/2025-03-symm-io-stacking-judging/issues/575) · AuditVault [#55104](https://github.com/Auditware/AuditVault/blob/main/findings/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst.md)
**Real code:** [`token/contracts/staking/SymmStaking.sol`](https://github.com/sherlock-audit/2025-03-symm-io-stacking/blob/main/token/contracts/staking/SymmStaking.sol) @ `d7cf7fc96af1c25b53a7b500a98b411cd018c0d3`
**Severity:** High — direct, permanent loss of low-decimal (USDC/USDT) staking rewards.

This PoC deploys the **real, unmodified `SymmStaking`** audited source (compiled with OpenZeppelin upgradeable v5.1.0, the versions the repo pins) and reproduces the reward-truncation griefing with concrete numbers. Only the SYMM/USDC tokens are minimal real ERC20s — the staking math treats them as opaque tokens, so only their `decimals` matter.

## Root cause

`rewardPerToken` accumulates the per-token reward with a `1e18` factor that up-scales the **staking** token (18-decimal SYMM) but performs **no up-scaling of the reward token**:

```solidity
// SymmStaking.sol L194-L202
function rewardPerToken(address _rewardsToken) public view returns (uint256) {
    if (totalSupply == 0) return rewardState[_rewardsToken].perTokenStored;
    return
        rewardState[_rewardsToken].perTokenStored +
        (((lastTimeRewardApplicable(_rewardsToken) - rewardState[_rewardsToken].lastUpdated)
            * rewardState[_rewardsToken].rate * 1e18) / totalSupply);   // <-- no reward up-scaling
}
```

For a 6-decimal reward the increment `(elapsed * rate * 1e18) / totalSupply` is tiny, and `_updateRewardsStates` writes `perTokenStored` **and** advances `lastUpdated` on every call:

```solidity
// SymmStaking.sol L406-L423
state.perTokenStored = rewardPerToken(token);            // increment truncates to 0
state.lastUpdated   = lastTimeRewardApplicable(token);   // clock advances anyway
```

So if the increment for the elapsed window rounds down to zero, the accrued rewards are silently discarded, yet `lastUpdated` moves forward — permanently.

## The numbers

- Total staked: `1,000,000 SYMM` = `1e24` wei.
- Reward: `1,209.6 USDC` (6dp) over `DEFAULT_REWARDS_DURATION` = 1 week (604 800 s).
- `rate = 1_209_600_000 / 604_800 = 2000` usdc-wei/s (this alone is **not** truncated).
- Per-token increment over `Δt` seconds: `Δt * 2000 * 1e18 / 1e24 = Δt * 2000 / 1e6`.
- The increment becomes `≥ 1` only once `Δt ≥ 500 s`. Any `_updateRewardsStates` firing more often than every ~500 s truncates the increment to **0**.

An attacker calls `deposit`/`withdraw`/`claimRewards`/`notifyRewardAmount` (all call `_updateRewardsStates`) every **249 blocks (498 s < 500 s)**. Every poke rounds the increment to `0` while advancing `lastUpdated`, so after a full week the staker's `earned` is `0` and the entire `1,209.6 USDC` is stranded in the contract.

## Attack flow

```mermaid
sequenceDiagram
    participant A as Attacker
    participant S as SymmStaking (real)
    participant V as Victim staker
    Note over S: 1,000,000 SYMM staked<br/>1,209.6 USDC reward, rate = 2000/s
    loop every 249 blocks (498s) for 1 week
        A->>S: deposit(1 wei) -> _updateRewardsStates
        Note over S: increment = 498*2000*1e18/1e24 = 0<br/>perTokenStored stays 0, lastUpdated += 498s
    end
    V->>S: claimRewards()
    S-->>V: 0 USDC (earned rounded to 0)
    Note over S: 1,209.6 USDC permanently stranded
```

## Proof — assertions with numbers

`test/…_exp.sol` deploys the real `SymmStaking` and proves both directions:

- **Griefed (`testFrequentUpdatesRoundSixDecimalRewardsToZero`)** — poke every 498 s for a week →
  `rewardPerToken == 0`, `earned(victim) == 0`, `pendingRewards == 1_209_600_000`, victim claims **0 USDC**, and all `1,209.6 USDC` stays in the contract.
- **Control (`testInfrequentUpdateDistributesRewards`)** — identical setup but updated only **once** at week end → victim earns and claims **1,209 USDC**. This isolates the cause: the loss is due to the frequent updates, not an absent/unfunded reward.

## Fix

**Scale sub-18-decimal reward accrual and unscale it on claim.** `rewardPerToken` multiplies the elapsed accrual by `10^(18 - decimals)`, and `claim` divides that factor back out before the transfer. `tokenDecimals` is appended after `pendingRewards`, so existing slots stay put (`rewardState` remains slot 3). A public `getScalingFactor` and two errors are added.

```diff
+	mapping(address => uint8) public tokenDecimals;

+	function getScalingFactor(address token) public view returns (uint256) {
+		uint8 decimals = tokenDecimals[token];
+		if (decimals == 0 || decimals >= STANDARD_DECIMALS) return 1;
+		return 10 ** (STANDARD_DECIMALS - decimals);
+	}

 	function rewardPerToken(address _rewardsToken) public view returns (uint256) {
 		if (totalSupply == 0) {
 			return rewardState[_rewardsToken].perTokenStored;
 		}
+		uint256 scalingFactor = getScalingFactor(_rewardsToken);
 		return
 			rewardState[_rewardsToken].perTokenStored +
-			(((lastTimeRewardApplicable(_rewardsToken) - rewardState[_rewardsToken].lastUpdated) * rewardState[_rewardsToken].rate * 1e18) /
+			(((lastTimeRewardApplicable(_rewardsToken) - rewardState[_rewardsToken].lastUpdated) * rewardState[_rewardsToken].rate * 1e18 * scalingFactor) /
 				totalSupply);
 	}
```

```diff
 			rewardState[token].duration = DEFAULT_REWARDS_DURATION;
+			try IERC20Metadata(token).decimals() returns (uint8 decimals) {
+				if (decimals == 0) revert InvalidTokenDecimals(token, decimals);
+				tokenDecimals[token] = decimals;
+			} catch {
+				revert FailedToReadDecimals(token);
+			}
```

```diff
 			if (reward > 0) {
+				uint256 scalingFactor = getScalingFactor(token);
+				if (scalingFactor > 1) reward = reward / scalingFactor;
 				rewards[user][token] = 0;
 				pendingRewards[token] -= reward;
```

**Why it stops the exploit.** After 498 seconds at rate 2000, `rewardPerToken` returns `996_000_000_000` instead of 0. `Exploit.run()` requires 0, so it reverts with `increment should truncate to 0` and the 1-wei deposit rolls back. The staker then claims `996_000` USDC-wei for that window. The same 498-second cadence across the funded week pays `1_209_599_999` of the `1_209_600_000` USDC-wei, with 1 wei left from rounding.

**Provenance.** This is the fix Symmio shipped in [SYMM-IO/token#6](https://github.com/SYMM-IO/token/pull/6) (merge `8dc5780`). `configureRewardToken` stores `decimals()`, `rewardPerToken` scales by `10^(18 - decimals)`, and `_claimRewardsFor` divides before the transfer. Commit `00acc00` subtracts that unscaled amount from `pendingRewards`. The new mapping is appended after `pendingRewards` rather than inserted after `isRewardToken`, so the playground seed of `rewardState[usdc].lastUpdated` (slot 3) still lands. NatSpec from the pull request is omitted.

**Verified with Foundry.** Patched source: [patch/src/test/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst.sol](patch/src/test/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst.sol). Tests: [test/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst_patch.sol](test/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst_patch.sol).

```bash
cd 55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `testFrequentUpdatesRoundSixDecimalRewardsToZero` (control, original code) | PASS: `rewardPerToken` stays 0 and the staker claims 0 of `1_209_600_000` |
| `testInfrequentUpdateDistributesRewards` (control, original code) | PASS: one update at week end pays `1_209_000_000` |
| `test_patched_exploitBlocked` (same `Exploit.run()`, patched code) | PASS: reverts with `increment should truncate to 0`; the staker then claims `996_000` |
| `test_patched_frequentUpdatesStillDistribute` (functionality) | PASS: a week of 498s deposits pays `1_209_599_999`, 1 wei remains |
| `test_patched_eighteenDecimalRewardStillClaims` (functionality) | PASS: scale is 1, and 1 second at 1 token/sec pays `1e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `rewardPerToken` line that multiplies by `1e12`, where the 498s increment is `996_000_000_000`.

## Reproduce

```bash
_shared/run-poc/run_poc.sh 55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst_exp -vvvvv
```

Both tests print `[PASS]`. See `output.txt` for the recorded run.

## Mitigation

Up-scale low-decimal reward tokens (e.g. multiply by `1e12` for 6-decimal tokens) inside the reward accounting and divide back out on claim, so the per-token increment cannot round to zero for realistic update cadences.
