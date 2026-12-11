# Notional Finance: Curve-gauge LP stakers receive 0 accrued CRV on exit because _unstakeLpTokens calls withdr

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non.md -->

## Root cause

Curve-gauge LP stakers receive 0 accrued CRV on exit because _unstakeLpTokens calls withdraw(poolClaim) without the _claim_rewards flag (defaults False) and no reward-manager claim path exists, so 1000 CRV stays locked in the gauge, undelivered.

```solidity
            bool success = IConvexRewardPool(CONVEX_REWARD_POOL).withdrawAndUnwrap(poolClaim, false);
            require(success);
        } else {
            ICurveGauge(CURVE_GAUGE).withdraw(poolClaim); // @> no _claim_rewards flag (defaults False) & no reward-manager claim path -> accrued CRV never delivered on unstake
        }
    }
```

## Why it's exploitable here

Curve-gauge LP stakers receive 0 accrued CRV on exit because _unstakeLpTokens calls withdraw(poolClaim) without the _claim_rewards flag (defaults False) and no reward-manager claim path exists, so 1000 CRV stays locked in the gauge, undelivered.

## Attack path

```mermaid
flowchart TD
  S0["Convex path withdraws without claim"]
  S1["Fall through to Curve gauge branch"]
  S2["Withdraw without _claim_rewards flag"]
  S3["Gauge deposit interface"]
  S4["Two-arg withdraw exists in interface"]
  H["Curve-gauge LP stakers receive 0 accrued CRV on exit because _unstakeL"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4e4…`:

1. **L190** — Convex path withdraws without claim: The Convex branch calls `withdrawAndUnwrap(poolClaim, false)`, unwrapping the LP but passing false so rewards aren't claimed here either.
2. **L192** — Fall through to Curve gauge branch: Setup: the `else` selects the Curve gauge exit path taken when the position is staked directly in the gauge.
3. **L193** — Withdraw without _claim_rewards flag: Root cause: calls single-arg `withdraw(poolClaim)`; `_claim_rewards` defaults False, so accrued CRV is never pulled and stays stuck in the gauge.
4. **L201** — Gauge deposit interface: Setup: declares the gauge's `deposit` function in the interface.
5. **L202** — Two-arg withdraw exists in interface: The interface exposes `withdraw(_value, _claim_rewards)` — the claim-enabling overload the exit path should have called instead.
6. **L212** — Store Convex reward pool address: Setup: immutable `CONVEX_REWARD_POOL` holds the Convex pool address used by the other exit branch.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Curve-gauge LP stakers receive 0 accrued CRV on exit because _unstakeLpTokens calls withdraw(poolClaim) without the _claim_rewards flag (def**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Claim the Curve gauge rewards through a reward manager on exit.** The strategy gets the claim
path of Notional's `CurveRewardManager`. `_executeClaim()` calls the gauge's `claim_rewards()`.
`exit()` runs it after the LP is unstaked, and a new `claimRewardTokens()` runs it at any time.
The verbatim `_unstakeLpTokens` is not changed and still calls `withdraw(poolClaim)` without the
flag, as in Notional's fix. No state variable is added and the existing functions keep their
signatures.

```diff
     function exit(uint256 poolClaim) external {
         _unstakeLpTokens(poolClaim);
+        _executeClaim(); // FIX: the reward manager's update after the share burn claims the gauge rewards
     }
```

```diff
     // ---- end verbatim ----
+
+    // FIX (notional-exponent PR #28): a reward manager for the pure Curve gauge.
+    /// @notice Claims accrued gauge rewards to the strategy at any time
+    ///         (AbstractRewardManager.claimRewardTokens).
+    function claimRewardTokens() external {
+        _executeClaim();
+    }
+
+    /// @dev CurveRewardManager._executeClaim: pull the accrued rewards out of the gauge.
+    function _executeClaim() internal {
+        ICurveGauge(CURVE_GAUGE).claim_rewards();
+    }
 }
```

**Why it stops the exploit.** The harm is that the strategy exits a pure Curve gauge position and
the 1000 CRV accrued to it stays in the gauge, because nothing ever claims it. With the fix,
`exit()` withdraws the 100 LP as before and then calls `claim_rewards()`, so the 1000 CRV moves
from the gauge to the strategy. The run's check that the strategy got 0 CRV
(`require(buggyStrategyCrv == 0)`) reverts with `buggy path delivered rewards`. The whole run is
rolled back and the sink holds 0 LOCKED-CRV. Replaying the same deposit, accrue and exit cycle on
the patched strategy leaves it with 1000 CRV and the gauge with none.

**Provenance.** MixBytes recommended a reward manager for the Curve gauge. Notional shipped one in
[notional-exponent PR #28](https://github.com/notional-finance/notional-exponent/pull/28)
("fix: adding direct curve gauge claim"), the PR the client commentary links as
`notional-v4/pull/28`. Its `CurveRewardManager._executeClaim()` calls `claim_rewards()` on the
gauge and `MINTER.mint(gauge)`. The existing `AbstractRewardManager` runs that claim from
`claimRewardTokens()` and from `updateAccountRewards()`, which `RewardManagerMixin._burnShares`
calls after the shares are burned. The PR does not change `_unstakeLpTokens`. The PoC's strategy
has no reward manager, so the patch puts that claim path in the strategy itself: `exit()` claims
after unstaking, and `claimRewardTokens()` exposes the claim. The minter call is left out because
the PoC's gauge double pays CRV through `claim_rewards()` and has no minter. Splitting the claimed
rewards across vault shares is outside this reduction. The PoC's `CurveConvex2TokenFixed` control,
which uses `withdraw(poolClaim, true)`, is a different fix and is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non.sol](patch/src/test/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non.sol);
[test/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non_patch.sol](test/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unstakeDoesNotDeliverGaugeRewards` (control, original code) | PASS: strategy receives 0 CRV on exit, 1000 CRV stays in the gauge, 1000 LOCKED-CRV marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy path delivered rewards`; 0 LOCKED-CRV marked; the replayed exit delivers 1000 CRV and leaves the gauge with 0 |
| `test_patched_stakeClaimAndExitStillWork` (functionality) | PASS: 400 CRV claimed while the 100 LP stays staked; a 40 LP partial exit returns 40 LP and the 600 CRV accrued since; the final exit returns all LP with no double payout |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed strategy. "Go to the fix" stops on the `claim_rewards()` call that
`exit()` now makes after unstaking.
