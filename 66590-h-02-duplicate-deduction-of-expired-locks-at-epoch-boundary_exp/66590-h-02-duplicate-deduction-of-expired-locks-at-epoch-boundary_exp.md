# Regnum Aurum: an epoch-boundary checkpoint subtracts the same expired lock twice and the vote stays 158

> **Vulnerability classes:** `vuln/governance/proposal-manipulation` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary.md -->
<!-- date: 2026-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Voting power stays 158 instead of decaying to 133, so the lock beats a 140-vote counterparty |
| **Vulnerable contract** | `LockManager.decayBias` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | A zero-duration epoch boundary subtracts the expired-lock bucket again |

## TL;DR

`_decayBias` rounds the start timestamp up to a week and, on every loop, subtracts `userTotalLockedAtEpochEnd` for that boundary. A checkpoint that ends exactly on the boundary does not zero the mapping. The next walk starts on that same boundary, so the first iteration has duration 0 and still subtracts the residual 100. The remaining 100 of active lock is then decayed from a zero base. Bias stays 158. Skipping the subtraction when duration is 0 decays that bias to 133 over the following week. 158 beats a 140-vote counterparty. 133 does not.

## The vulnerable code

```solidity
uint256 duration = epochEnd - currentTimestamp;
uint256 decayAmount = (effectiveTotalLocked * duration) / MAX_TIME;
decayedBias -= int128(int256(decayAmount));
// @> VULN: duration 0 still subtracts the expired-lock bucket a second time
effectiveTotalLocked = _decrease(user, effectiveTotalLocked, epochEnd);
```

`_roundUpToWeek` returns a timestamp that is already on a boundary unchanged, which is the finding's `_roundUpToWeekInternal` behavior.

## Root cause

The expired-lock mapping is not cleared when the boundary is processed, and the next decay treats that boundary as a new iteration even though no time has elapsed.

## Preconditions

- One lock of 100 expired at week 1. The mapping still holds 100. Another 100 remains locked.
- The stored bias at that boundary is 158 and the stored locked base is 100.
- The next checkpoint ends at week 2. `MAX_TIME` is 4 weeks.

## Attack walkthrough

1. Start the decay at week 1 and end it at week 2.
2. The first iteration has duration 0 and subtracts 100. The base becomes 0.
3. The second iteration decays `0 * 1 week / 4 weeks`. Bias stays 158.
4. The same walk that skips a zero duration keeps the base at 100 and decays bias by 25, to 133.

## Diagrams

```mermaid
flowchart TD
    A["Checkpoint ends on week 1 and leaves the 100 bucket set"] --> B["Next decay starts on that same boundary"]
    B --> C["Duration is 0"]
    C --> D["VULN subtracts the 100 bucket again"]
    D --> E["Active base is 0 so the next week decays nothing"]
    E --> F["Bias stays 158 and beats a 140 vote"]
    C --> G["Skip the subtraction and bias decays to 133"]
```

## Impact

The lock keeps 25 more voting power than the fair decay and wins a vote a 140-vote counterparty should win. Repeating the boundary interaction can pin the decay base at zero while locks are still active, which is the non-decaying voting power the finding describes.

## Remediation

Zero `userTotalLockedAtEpochEnd` when the epoch is processed, or skip `_decrease` when `duration` is 0. The fair function in this file does the second.

## Fix

**Skip the expired-lock subtraction when no time has elapsed to the boundary.** In `decayBias`,
`_decrease` now runs only when `duration > 0`. The call line and the comment above it are
replaced in place; line numbers, the storage layout and the interface are unchanged.

```diff
             uint256 duration = epochEnd - currentTimestamp;
             uint256 decayAmount = (effectiveTotalLocked * duration) / MAX_TIME;
             decayedBias -= int128(int256(decayAmount));
-            // @> VULN: duration 0 still subtracts the expired-lock bucket a second time
-            effectiveTotalLocked = _decrease(user, effectiveTotalLocked, epochEnd);
+            // FIX: duration 0 means this boundary was already processed; do not subtract its bucket again
+            if (duration > 0) effectiveTotalLocked = _decrease(user, effectiveTotalLocked, epochEnd);
             currentTimestamp = epochEnd;
             epochEnd += WEEK;
         }
```

**Why it stops the exploit.** The walk from week 1 to week 2 starts on the boundary the previous
checkpoint already processed, so its first iteration has duration 0. The patched loop no longer
subtracts the residual 100 there. The base stays 100, the following week decays the bias by
100 * 7 / 28 = 25, and `decayBias` returns 133 with base 100, the same as the file's `fairDecay`.
The run's check that the base was zeroed (`require(buggyBase == 0, ...)`) reverts with
`active lock base was deducted twice down to 0`, and the vote of 133 loses to the 140
counterparty.

**Provenance.** Pashov Audit Group's recommendation for H-02
([report](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2026-03-21.md)):
zero the `userTotalLockedAtEpochEnd` entry in `_checkpointExpiredLocksCumulative` when an epoch is
processed, or skip the epoch-bucket subtraction when `duration` is 0. The finding is marked
Resolved and the report names a fixes-review commit (`1da61a2`) in
`RegnumAurumAcquisitionCorp/contracts`, but that repository is not public, so the shipped change
could not be checked. The reduced model has no checkpoint function (the residual bucket is set
directly), so the patch applies the second option, which holds whether or not the mapping was
zeroed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary.sol](patch/src/test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary.sol);
[test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary_patch.sol](test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_vote_stays_158` (control, original code) | PASS: bias 158 with base 0; the fair walk gives 133 with base 100 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `active lock base was deducted twice down to 0`; `decayBias` from week 1 to week 2 returns 133 with base 100 |
| `test_patched_decayAcrossBoundaryStillDeductsExpiredLocks` (functionality) | PASS: one walk from day 3 to week 2 subtracts the expiring 100 once (1000 → 947, base 100); two checkpoints split on week 1 give the same 947 and base 100; a lock with no expiry decays 280 over 4 weeks |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `LockManager`. "Go to the fix" stops on the first loop iteration, where
duration is 0 and the bucket is no longer subtracted.

## How to reproduce

```bash
cd 66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2026-03-21.md
- Reduced source: `test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary.sol`
