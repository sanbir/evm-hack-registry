# Regnum Aurum: getNextCycleStart skips a week and one staker takes the whole pot

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/arithmetic/precision-loss`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 604800000000000000 reward wei taken from the second staker |
| **Vulnerable contract** | `GaugeRewardsDistributor.getNextCycleStart` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (staker A) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · timestamp 1784893842 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Floor division at an exact cycle boundary returns one duration late |

## TL;DR

This is the same H-30 as AuditVault 66192, stored under a second id. Called at the exact end of a 7-day cycle, `getNextCycleStart` returns `timestamp + 7 days` instead of `timestamp`. `periodFinish` becomes `timestamp + 14 days`. Leftover rewards are booked for two weeks against one week of tokens. Staker A is paid the whole pot, 604800000000000000 wei. Staker B is paid 0.

## Background

Pashov Audit Group, Regnum Aurum review dated 2025-05-06, finding H-30. The helper is used when a distribution cycle ends. The report shows the same leftover formula in `GaugeRewardsDistributor` and `BaseGauge`: `leftover = remaining * rate`, with `remaining = periodFinish - timestamp`.

## The vulnerable code

```solidity
uint256 timeElapsedSinceFirst = block.timestamp - firstCycleStart;
return firstCycleStart + ((timeElapsedSinceFirst / DURATION) + 1) * DURATION; // @> VULN
```

```diff
- uint256 completedCycles = timeElapsedSinceFirst / DURATION;
- return firstCycleStart + (completedCycles + 1) * DURATION;
+ uint256 completedCycles = (timeElapsedSinceFirst + DURATION - 1) / DURATION;
+ return firstCycleStart + completedCycles * DURATION;
```

## Root cause

At an exact multiple of `DURATION`, truncating division already counts every completed cycle. The extra `+ 1` skips the cycle that starts at `block.timestamp`. Adding another duration when the finish is stored extends the cycle by a full extra week, and the leftover product doubles.

## Preconditions

- The call happens when `block.timestamp - firstCycleStart` is an exact multiple of 7 days.
- The gauge's token balance is exactly one week of the current rate, `604800 * 1e12` wei.
- Two stakers share the booked leftover equally.

## Attack walkthrough

1. Roll at the boundary.
2. The helper returns now plus 7 days.
3. Leftover is booked as two weeks of emissions.
4. Each staker is owed half of that, equal to the entire balance.
5. Staker A receives 604800000000000000 wei.
6. Staker B receives 0.

## Diagrams

```mermaid
flowchart TD
    A["Roll exactly at a 7-day boundary"] --> B["VULN floor division returns now plus 7 days"]
    B --> C["periodFinish is now plus 14 days"]
    C --> D["Leftover is booked as two weeks of rewards"]
    D --> E["Staker A is paid the entire funded week"]
    E --> F["Staker B is paid 0"]
```

## Impact

Staker B loses their half of the funded week, 302400000000000000 wei, because staker A is paid the whole balance against a doubled leftover. The fixed helper returns the boundary, books one week, and leaves enough for both stakers.

## Remediation

Round the elapsed time up by `DURATION - 1` before dividing, and return `firstCycleStart + completedCycles * DURATION`.

## Fix

**Round the elapsed cycle count up and drop the extra cycle in getNextCycleStart.** `getNextCycleStart`
counts completed cycles with `(timeElapsedSinceFirst + (DURATION - 1)) / DURATION` and returns
`firstCycleStart + completedCycles * DURATION`, with no `+ 1`. That is the only change: the storage
layout, the interface, `roll`, `settle` and the reference helper `getNextCycleStartFixed` are as before.

```diff
         uint256 timeElapsedSinceFirst = block.timestamp - firstCycleStart;
-        return firstCycleStart + ((timeElapsedSinceFirst / DURATION) + 1) * DURATION; // @> VULN: floor division at an exact boundary skips the cycle that is starting now
-        // FIX: completedCycles = (timeElapsedSinceFirst + DURATION - 1) / DURATION;
-        // FIX: return firstCycleStart + completedCycles * DURATION;
+        uint256 completedCycles = (timeElapsedSinceFirst + (DURATION - 1)) / DURATION; // FIX: round up, so an exact boundary counts as the cycle starting now
+        return firstCycleStart + completedCycles * DURATION; // FIX: no extra + 1; at a boundary this is block.timestamp itself
+        // Mid-cycle the result is unchanged: the next boundary after block.timestamp.
     }
```

**Why it stops the exploit.** The harm comes from the roll at the exact boundary: the old helper
returned `timestamp + 7 days`, `periodFinish` landed 14 days out and the leftover was booked as two
weeks (1209600000000000000 wei) against a one-week pot. With the fix the helper returns the timestamp
itself, `periodFinish` is `timestamp + 7 days` and the leftover is 604800000000000000 wei, the gauge's
balance. Each staker is owed 302400000000000000 wei and both are paid in full. The run's check that the
leftover was doubled (`require(gauge.leftover() == 2 * 7 days * 1e12, "leftover doubled")`) reverts, the
whole run is rolled back, staker A ends with 0 and the gauge keeps all 604800000000000000 wei. Away from
a boundary nothing changes: mid-cycle the rounded-up count equals the old `floor + 1`.

**Provenance.** Pashov Audit Group's recommendation for H-30 in the Regnum Aurum review of 2025-05-06
(see the AuditVault finding linked in Sources; AuditVault files the same finding as 66192 too), adopted
as written except that `DURATION - 1` is parenthesized. The value is identical; the parentheses only make
the via-IR compiler attribute the fixed return to its own line, so the Playground can stop on it. The
`pashov/audits` repository no longer has the Regnum Aurum report and no public Regnum Aurum contracts
repository was found, so no shipped fix commit could be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of.sol](patch/src/test/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of.sol);
[test/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of_patch.sol](test/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_boundary_pays_one_staker_the_whole_week` (control, original code) | PASS: leftover 2 weeks, `periodFinish` = TS + 14 days, A paid 604800000000000000, B paid 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `leftover doubled`; gauge keeps 604800000000000000, A holds 0. The same roll then books 604800000000000000 and pays A and B 302400000000000000 each |
| `test_patched_nextCycleStartAtAndBetweenBoundaries` (functionality) | PASS: mid-cycle returns the next boundary as before; four exact boundaries return themselves; zero elapsed returns `firstCycleStart` |
| `test_patched_rollAtLaterBoundarySplitsTheWeek` (functionality) | PASS: a roll at the next boundary books one week and splits it evenly |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the return that now gives the boundary itself.

## How to reproduce

```bash
cd 66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of_exp
forge test -vv
```

Both tests pass. The exploit test asserts the doubled leftover and the zero payment to staker B. The control asserts the fixed helper returns the warp timestamp. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Same report text is also filed as AuditVault 66192.
