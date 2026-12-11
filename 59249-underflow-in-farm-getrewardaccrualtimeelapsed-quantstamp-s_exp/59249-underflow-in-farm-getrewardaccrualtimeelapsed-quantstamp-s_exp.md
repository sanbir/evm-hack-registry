# Sperax Farms: future farm-start underflows elapsed time, letting the first depositor drain the whole reward pool

> **Vulnerability classes:** arithmetic-underflow, reward-accounting, timestamp-dependence
> **Reproduction:** Faithful minimal reproduction. The vulnerable `_getRewardAccrualTimeElapsed()` is reproduced VERBATIM (marked `@>`); everything else is a minimal double. Local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-spe.md -->

The harm is immediate and total: a Farm is configured with a start time in the future, but deposits are already open. The **first depositor** deposits **before** that start time, an unchecked subtraction underflows the elapsed-time value to ~2²⁵⁶, and the reward accrual is clamped to the Farm's entire reward-token balance. That whole balance — **1,000,000 reward tokens** in this reproduction — is credited to the sole depositor, who claims it and drains the pool in a single transaction.

## Root cause

At setup, `_setupFarm()` writes the (possibly future) `farmStartTime` into `lastFundUpdateTime`. Deposits are already permitted at that point, and every deposit calls `_updateFarmRewardData()`, which asks `_getRewardAccrualTimeElapsed()` how much time has passed since the last update. That helper subtracts inside an `unchecked` block with no guard for a future start time:

```solidity
function _getRewardAccrualTimeElapsed() internal view returns (uint256) {
    unchecked {
        return block.timestamp - lastFundUpdateTime; // @> underflows when lastFundUpdateTime is a FUTURE start time
    }
}
```

When `block.timestamp < lastFundUpdateTime` (now is before the configured start), `block.timestamp - lastFundUpdateTime` wraps to roughly `type(uint256).max` instead of the intended `0`. That colossal "elapsed time" then flows straight into the reward math.

## Why it's exploitable here

- **Attacker-controlled trigger, no privilege required:** anyone can call `deposit()` in the open window between farm setup and the configured start time — exactly the state where the underflow fires.
- **No guard on the subtraction:** `_getRewardAccrualTimeElapsed()` never checks whether `lastFundUpdateTime` is in the future, and the `unchecked` block suppresses the revert that would otherwise catch the underflow.
- **The pool funds the loss:** `_getAccRewards()` clamps the (absurd) accrual to the Farm's own reward-token balance, so the pre-funded reward pool is what gets handed to the depositor.
- **Sole-depositor concentration:** because the attacker is the only liquidity provider at that moment, the inflated `accRewardPerShare` is entirely theirs — 100% of the reward balance, claimable immediately.

## Attack path

```mermaid
flowchart TD
    A["Farm.setupFarm(start = now + 2, rate = 1)"] --> B["lastFundUpdateTime = future start time"]
    B --> C["Attacker deposits 100 LP before start (now < start)"]
    C --> D["_getRewardAccrualTimeElapsed: now - future underflows to ~2^256"]
    D --> E["_getAccRewards clamps accrual to full reward balance"]
    E --> F["accRewardPerShare credits entire pool to sole depositor"]
    F --> G["Attacker claims and drains 1,000,000 reward tokens"]
```

## Marked-line walkthrough (Playground)

1. **Line 87** — VULN: `block.timestamp - lastFundUpdateTime` executes in an `unchecked` block. With `block.timestamp = 1` and a future `lastFundUpdateTime = 2`, the subtraction wraps to ~2²⁵⁶ instead of reverting or returning 0. This underflowed value is the "elapsed time" the reward math trusts.
2. **Line 97** — `accRewards = rwdSupply`: `_getAccRewards()` computes `time * rewardRate`, which vastly exceeds the real reward supply, so it is clamped to the Farm's entire reward-token balance (`rwdSupply`). The whole pool is now the accrual for this single update.
3. **Line 106** — `accRewardPerShare += (accRewards * PRECISION) / totalLiquidity`: the full-balance accrual is folded into the per-share accumulator against the sole depositor's liquidity, allocating 100% of the reward pool to the attacker, who then `claim()`s and drains it.

## PoC

```bash
cd 59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s_exp
forge test -vv
```

The exploit test asserts the attacker walks away with **1,000,000 reward tokens** and the Farm's reward balance is left at **0**; the fixed-variant control runs the identical setup/deposit/claim against `FarmFixed` and asserts **0 tokens stolen** (the future-start check returns `0` elapsed time, so no rewards accrue). Served at `/hacks/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s/`.

## Remediation

In `_getRewardAccrualTimeElapsed()`, return `0` when the start time is in the future (or unset) instead of letting the unchecked subtraction underflow. Tracking `farmStartTime` separately from `lastFundUpdateTime` makes the intent explicit.

```diff
 function _getRewardAccrualTimeElapsed() internal view returns (uint256) {
-    unchecked {
-        return block.timestamp - lastFundUpdateTime; // underflows for a future start
-    }
+    if (lastFundUpdateTime == 0 || block.timestamp < lastFundUpdateTime) {
+        return 0;
+    }
+    return block.timestamp - lastFundUpdateTime;
 }
```

The Sperax team fixed this by replacing `lastFundUpdateTime` with a dedicated `farmStartTime` in the accrual helper, so `_getRewardAccrualTimeElapsed()` returns `0` when `block.timestamp` precedes the start (or `lastFundUpdateTime == 0`). Fixed in commit `edb854e128420bb1723ef517f79c06b08bfbb6d7`.

## Fix

**Keep the farm start time separate and accrue nothing before it.** `setupFarm()` writes the
start time to a new `farmStartTime` variable (appended after the existing state, so no slot
moves) instead of `lastFundUpdateTime`, and `_getRewardAccrualTimeElapsed()` returns 0 while the
start is in the future or before the first update. Nothing else in the Farm changes, and its
external interface only gains the `farmStartTime()` getter. This is the fix Sperax shipped
([Demeter-Protocol commit edb854e](https://github.com/Sperax/Demeter-Protocol/commit/edb854e128420bb1723ef517f79c06b08bfbb6d7)).

```diff
     mapping(address => uint256) public userLiquidity;
     mapping(address => uint256) public userRewardDebt;
+    uint256 public farmStartTime; // FIX: the start time gets its own slot (appended, layout unchanged)
 
     /// @notice Setup stores the (possibly future) start time into farmStartTime.
     function setupFarm(uint256 _farmStartTime, uint256 _rewardRate) external {
-        lastFundUpdateTime = _farmStartTime;
+        farmStartTime = _farmStartTime; // FIX: was `lastFundUpdateTime = _farmStartTime`
         rewardRate = _rewardRate;
     }
 
     function _getRewardAccrualTimeElapsed() internal view returns (uint256) {
+        if (farmStartTime > block.timestamp || lastFundUpdateTime == 0) {
+            return 0; // FIX: nothing accrues before the farm starts or before the first update
+        }
         unchecked {
-            return block.timestamp - lastFundUpdateTime; // @> underflows when lastFundUpdateTime is a FUTURE start time
+            return block.timestamp - lastFundUpdateTime; // lastFundUpdateTime is only ever a past block.timestamp now
         }
     }
```

**Why it stops the exploit.** The attack deposits while `block.timestamp` is 2 seconds before the
configured start. On the original code `lastFundUpdateTime` holds that future time and the
unchecked subtraction wraps to about 2²⁵⁶, which `_getAccRewards()` clamps to the whole
1,000,000-token pool. With the fix `lastFundUpdateTime` is only ever set to a past
`block.timestamp`, and the deposit returns 0 elapsed time because `farmStartTime` is still in the
future. `accRewardPerShare` stays 0, the claim pays 0, and the Farm keeps all 1,000,000 reward
tokens. The `lastFundUpdateTime == 0` check matters too: without it, a farm whose start has
already passed would compute `block.timestamp - 0` on its first deposit and hand out the pool
the same way.

**Provenance.** Quantstamp recommended returning 0 when `lastFundUpdateTime` is in the future.
Sperax shipped a fuller fix in commit `edb854e` ("Audit Fixes: QS-1"): the separate
`farmStartTime` variable and the early `return 0` shown above. The patch applies those two
`Farm.sol` changes to the PoC's Farm double. The commit's other changes (`updateFarmStartTime`,
`UniV3ActiveLiquidityFarm`, `ExpirableFarm`) touch code this double does not have; its change to
update `lastFundUpdateTime` on every call is already how the double behaves.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s.sol](patch/src/test/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s.sol);
[test/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s_patch.sol](test/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_drains_all_reward_tokens` (control, original code) | PASS: the attacker claims all 1,000,000 reward tokens, the Farm is left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the claim pays 0, ATTACKER holds 0, the Farm keeps 1,000,000, `accRewardPerShare` stays 0 |
| `test_patched_rewardsAccrueAndSplitAfterStart` (functionality) | PASS: a started farm pays 100 tokens for 100 s at 1/s, then splits 40 tokens 10/30 between 100 and 300 of liquidity |
| `test_patched_futureStartAccruesNothingEarly` (functionality) | PASS: a claim before the start pays 0 and the pool is untouched; after the start, rewards accrue at 1 token/s (100 tokens between two claims 100 s apart) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Farm. "Go to the fix" stops on the `return 0` that the deposit
now takes instead of the underflowing subtraction.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-spe.md
- Quantstamp report (Sperax Farms): https://certificate.quantstamp.com/full/sperax-farms/e6f8e3b1-d55d-4c05-91da-30d4a4bb7633/index.html
- Fix commit: `edb854e128420bb1723ef517f79c06b08bfbb6d7`
