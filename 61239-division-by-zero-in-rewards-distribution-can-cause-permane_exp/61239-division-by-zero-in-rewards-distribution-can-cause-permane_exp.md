# Suzaku: Reward distribution divides by a zero historical-epoch stake, bricking the epoch forever

> **Vulnerability classes:** vuln/division-by-zero · vuln/permanent-dos · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61239-division-by-zero-in-rewards-distribution-can-cause-permanent.md -->

## Root cause

distribution fetches the CURRENT asset classes but reads the PAST epoch's totalStakeCache, which is 0 for an asset class that had no stake in that epoch. `Math.mulDiv(operatorStake, BASIS_POINTS_DENOMINATOR, totalStake)` (line 147) then divides by zero and reverts — permanently bricking that epoch's reward distribution.

```solidity
            uint16 assetClassShare = rewardsSharePerAssetClass[assetClasses[i]];

            uint256 shareForClass = Math.mulDiv(
                Math.mulDiv(operatorStake, BASIS_POINTS_DENOMINATOR, totalStake), // @> DIVISION BY ZERO: totalStake == 0 for historical epoch
                assetClassShare,
```

## Why it's exploitable here

- The code fetches the CURRENT asset classes but the HISTORICAL epoch's stake, which can be 0 for a class that did not exist/stake then.
- `mulDiv(_, _, totalStake)` with `totalStake == 0` reverts on division by zero.
- The revert is deterministic and unavoidable, so the epoch's rewards can never be distributed.

## Attack path

```mermaid
flowchart TD
  A["Distribute rewards for a historical epoch"] --> B["Fetch CURRENT asset classes"]
  B --> C["Read PAST epoch totalStakeCache == 0"]
  C --> D["mulDiv(operatorStake, BP, totalStake=0)"]
  D --> E["Division by zero → revert"]
  E --> F["Epoch's 1,000 ETH rewards permanently bricked"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `Rewards`:

1. **Line 140** — getAssetClassIds() returns the classes that exist NOW, not those staked in the historical epoch.
2. **Line 143** — **VULN.** totalStakeCache(epoch, class) is 0 for a class with no stake that epoch; the next line's mulDiv(operatorStake, BP, totalStake) (147) divides by zero and reverts forever, blocking the epoch's 1,000 ETH rewards.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 61239-division-by-zero-in-rewards-distribution-can-cause-permane_exp
forge test -vv
```

Expected: both tests PASS — the exploit test distributes an epoch with a zero-stake class and asserts the 1,000-ETH pool is permanently blocked; the fixed guard skips the class and distributes normally. The browser EVM Playground is served at `/hacks/61239-division-by-zero-in-rewards-distribution-can-cause-permane/`.

## Remediation

Guard `totalStake == 0` (skip the class or contribute a zero share) before the `mulDiv` division.

## Fix

**Skip asset classes whose historical total stake is zero.** `_calculateOperatorShare` now reads `totalStake` first and `continue`s when `totalStake == 0` or `assetClassShare == 0`, then fetches the operator's stake. Storage layout and the external interface stay the same. `RewardsFixed` in the PoC file is unchanged.

This is the change Suzaku shipped for this function ([commit 9ac7bf0](https://github.com/suzaku-network/suzaku-core/pull/155/commits/9ac7bf0dc8071b42e4621d453d52227cfc27a03f)). The same commit also skips vault-share math when `operatorActiveStake == 0`; this PoC models only `_calculateOperatorShare`.

```diff
         for (uint256 i = 0; i < assetClasses.length; i++) {
-            uint256 operatorStake = l1Middleware.getOperatorUsedStakeCachedPerEpoch(epoch, operator, assetClasses[i]);
             uint256 totalStake = l1Middleware.totalStakeCache(epoch, assetClasses[i]); // past epoch
             uint16 assetClassShare = rewardsSharePerAssetClass[assetClasses[i]];
+            if (totalStake == 0 || assetClassShare == 0) continue; // FIX: skip zero historical stake
+
+            uint256 operatorStake = l1Middleware.getOperatorUsedStakeCachedPerEpoch(epoch, operator, assetClasses[i]);
 
             uint256 shareForClass = Math.mulDiv(
-                Math.mulDiv(operatorStake, BASIS_POINTS_DENOMINATOR, totalStake), // @> DIVISION BY ZERO: totalStake == 0 for historical epoch
+                Math.mulDiv(operatorStake, BASIS_POINTS_DENOMINATOR, totalStake),
                 assetClassShare,
                 BASIS_POINTS_DENOMINATOR
             );
```

**Why it stops the exploit.** The run still adds class 4 after epoch 1, so `totalStakeCache(1, 4)` is 0. On the patched check that class is skipped, `mulDiv` is never called with a zero denominator, and `distributeRewards` returns. Classes 1–3 still contribute, `totalShare` is 4500, and the marker mints 0 to the sink. On the original code the same call reverted and the marker recorded 1,000 ETH of blocked epoch rewards.

**Provenance.** Cyfrin recommended skipping an asset class when total stake is 0. Suzaku shipped that skip in commit 9ac7bf0, together with a skip when the class share is 0 and a later fetch of operator stake. The patch applies that shipped `_calculateOperatorShare` change to this PoC's `Rewards` contract.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61239-division-by-zero-in-rewards-distribution-can-cause-permane.sol](patch/src/test/61239-division-by-zero-in-rewards-distribution-can-cause-permane.sol); [test/61239-division-by-zero-in-rewards-distribution-can-cause-permane_patch.sol](test/61239-division-by-zero-in-rewards-distribution-can-cause-permane_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_divisionByZero_locksEpochRewards` (control, original code) | PASS: distribution reverts; marker records 1,000 ETH locked at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: distribution succeeds; `totalShare` 4500; marker records 0 |
| `test_patched_distributionStillWorks` (honest distribution) | PASS: three staked classes still yield 4500; a later zero-stake class is skipped; a zero class share is skipped |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed `Rewards` contract. "Go to the fix" stops on the new `continue` when class 4's historical `totalStake` is 0.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61239-division-by-zero-in-rewards-distribution-can-cause-permanent.md
