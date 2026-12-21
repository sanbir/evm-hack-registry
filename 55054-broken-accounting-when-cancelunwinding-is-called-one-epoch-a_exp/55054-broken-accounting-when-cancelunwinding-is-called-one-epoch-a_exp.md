# infiniFi — cancelling an unwind one epoch later locks 800 receipt tokens

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | infiniFi UnwindingModule |
| **Finding** | Spearbit / R0bert, AuditVault 55054 |
| **Vulnerable code** | `cancelUnwinding` subtracts `rewardWeightDecrease` when `currentEpoch == fromEpoch` |
| **Harm** | 800 receipt tokens stay in the module. The next epoch's settlement underflows. |
| **Chain** | local synthetic |

## TL;DR

`startUnwinding` stores the slope at `fromEpoch = next epoch`. `cancelUnwinding` allows the cancel once `currentEpoch >= fromEpoch`. On the epoch the slope was scheduled for, `_getLastGlobalPoint` stops before that epoch, and the function still subtracts `rewardWeightDecrease`. The stored decrease is now too small for a slope that ends at this epoch. One epoch later `_getLastGlobalPoint` underflows, `settle` reverts, and 800 receipt tokens cannot be paid out. Cancelling in the start epoch, before `fromEpoch`, clears the unapplied slope and `settle` pays the 800.

Epochs are an integer. `advanceEpoch()` adds one. Nothing in `run()` warps time.

## The vulnerable code

```solidity
GlobalPoint memory point = _getLastGlobalPoint();
// @> VULN: fromEpoch has not been rolled in, but its slope is subtracted anyway.
point.totalRewardWeightDecrease -= pos.rewardWeightDecrease;
point.totalRewardWeight -= userRewardWeight;
_updateGlobalPoint(point);
```

`_getLastGlobalPoint` loops `for (epoch = point.epoch; epoch < currentEpoch; epoch++)`, so the current epoch's `rewardWeightDecreases` entry is not applied. The fix is `require(currentEpoch > position.fromEpoch)`.

## Root cause

The slope is booked at a future epoch and removed from the global point as if that epoch had already been rolled. A later roll still sees the ending slope (`rewardWeightIncreases[2] = 150`) and subtracts it from a decrease that is only 100. The subtraction underflows. Settlement never completes.

## Preconditions

A position is started in epoch 1, so `fromEpoch` is 2. Another slope of 150 is scheduled to end at epoch 2, which the stored decrease of 200 can absorb. The module holds 800 receipt tokens. The user cancels in epoch 2 and someone settles in epoch 3.

## Attack walkthrough

1. Unwinding starts. The slope of 100 is stored at epoch 2. 800 receipt tokens are minted to the module.
2. `advanceEpoch` moves to 2. `cancelUnwinding` passes `currentEpoch >= fromEpoch` and subtracts 100 from `totalRewardWeightDecrease` before epoch 2 is rolled.
3. `advanceEpoch` moves to 3. `settle` calls `_getLastGlobalPoint`, which processes epoch 2: `100 - 150` underflows. The call reverts.
4. The module still holds 800. The caller holds 0.

The control calls `cancelSameEpoch` while the epoch is still 1. That drops the unapplied slope and does not subtract it from the global point. After two `advanceEpoch` calls, `settle` pays the 800.

## Diagrams

```mermaid
flowchart TD
    A["Start unwind in epoch 1, slope booked at epoch 2"] --> B["800 receipt tokens sit in the module"]
    B --> C["advanceEpoch to 2 and cancel"]
    C --> D["VULN: slope subtracted before epoch 2 is rolled"]
    D --> E["advanceEpoch to 3 and settle underflows"]
    E --> F["800 stays locked. Same-epoch cancel pays the 800"]
```

## Impact

800 receipt tokens cannot be settled. The module's balance stays 800 and the claimant receives 0. A cancel in the start epoch pays the same 800.

## Remediation

Require `currentEpoch > position.fromEpoch` before cancelling, so the slope has been rolled into the global point before it is removed. Do not subtract a slope the point has not absorbed.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a.md
- Spearbit report (infiniFi, March 2025, R0bert): https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf
- Vulnerable function: `InfiniFi-Labs/infinifi-protocol` `src/locking/UnwindingModule.sol` `cancelUnwinding` (fixed in commit a765744). The blamed update is `point.totalRewardWeightDecrease -= position.rewardWeightDecrease` after `_getLastGlobalPoint`, which does not process `fromEpoch`.

## Fix

**Clear the pending slope when cancelling on fromEpoch.** `cancelUnwinding` still allows a cancel when `currentEpoch == fromEpoch`. On that epoch it subtracts `rewardWeightDecrease` from `rewardWeightDecreases[currentEpoch]` and leaves the global point's decrease alone. After `fromEpoch`, it still subtracts from the point. Storage layout and the external interface are unchanged. This is the branch in the launched [`UnwindingModule`](https://github.com/InfiniFi-Labs/infinifi-protocol/blob/a18ac868e08c2b7af110c325ad64ebb466e31878/src/locking/UnwindingModule.sol#L215-L223).

```diff
         GlobalPoint memory point = _getLastGlobalPoint();
-        // @> VULN: fromEpoch has not been rolled in, but its slope is subtracted anyway.
-        point.totalRewardWeightDecrease -= pos.rewardWeightDecrease;
+        if (currentEpoch == pos.fromEpoch) {
+            // if cancelling unwinding on the first epoch, the reward weight has not started
+            // decreasing yet, so we do not need to update the global point's slope
+            // instead, we cancel the slope change that will happen in the next epoch
+            rewardWeightDecreases[currentEpoch] -= pos.rewardWeightDecrease;
+        } else {
+            // if cancelling unwinding after the first epoch, we correct the global point's slope
+            point.totalRewardWeightDecrease -= pos.rewardWeightDecrease;
+        }
         point.totalRewardWeight -= userRewardWeight;
```

**Why it stops the exploit.** The attack cancels when `currentEpoch` is 2, equal to `fromEpoch`, before that epoch is rolled in. The pending decrease of 100 is cleared and `totalRewardWeightDecrease` stays 200. The next roll is 200 - 150, so `settle` transfers the 800 instead of underflowing. `Exploit.run` then fails its own `require(settleReverted)`, and the run rolls back. The module's receipt balance stays 0.

**Provenance.** Spearbit recommended `require(currentEpoch > position.fromEpoch)` and the report records that as fixed in `infinifi-contracts` commit `a765744` (that repository is no longer public). The launched source, from the first public commit [a18ac868](https://github.com/InfiniFi-Labs/infinifi-protocol/commit/a18ac868e08c2b7af110c325ad64ebb466e31878) and still on master, keeps the `>=` check and removes `rewardWeightDecreases[currentEpoch]` when `currentEpoch == fromEpoch`. The patch is that branch, including the protocol's comments. A later `rewardShares` decrement on master is not part of this bug and is not included. The Remediation section above quotes the recommendation, not this shipped branch.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a.sol](patch/src/test/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a.sol); [test/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a_patch.sol](test/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_next_epoch_locks_800` (control, original code) | PASS: 800 locked in the module, caller received 0, settle reverted |
| `test_control_same_epoch_cancel_pays_800` (control, original code) | PASS: same-epoch cancel pays 800 and the module is empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `settle did not revert`; module balance 0, epoch stays 1, decrease stays 200e18 |
| `test_patched_cancelOnFromEpochPays800` (cancel on fromEpoch) | PASS: global decrease kept at 200e18, caller paid 800e18, module empty |
| `test_patched_cancelAfterFromEpochPays800` (cancel after fromEpoch) | PASS: global decrease 50e18, caller paid 800e18, module empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" stops on the subtraction from `rewardWeightDecreases[currentEpoch]`.
