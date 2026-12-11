# Regnum Aurum: an expired 7-day lock keeps a year of voting power

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/incorrect-state-transition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The expired minimum lock takes 50 of 100 RWA. Its correct voting power is 0 |
| **Vulnerable contract** | `PowerCheckpoint.getVotingPowerAtBlock` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`getVotingPowerAtBlock` passes `maxLockDuration` into `calculateExpectedBalanceAfterDecay` as the lock's total time. The report says that argument must be `lock.end - lock.start`. A 7-day lock queried at expiry therefore decays over 365 days, not 7. With both lockers posting 365e18, the expired lock and the year lock each have 358e18 votes, and each receives 50 of a 100 RWA reward. The fixed call returns 0 for the expired lock.

## The vulnerable code

```solidity
uint256 timeElapsed = blockTime - position.start;
uint256 totalTime = MAX_LOCK;
return calculateExpectedBalanceAfterDecay(position.amount, totalTime, timeElapsed, MAX_LOCK); // @> VULN: totalTime is maxLockDuration, not position.end - position.start
```

`MAX_LOCK` is 365 days and `MIN_LOCK` is 7 days, the durations named in the report. Decay is `amount * remaining / maxLock`, and it returns 0 once `timeElapsed >= totalTime`. The fixed function sets `totalTime = position.end - position.start`.

## Root cause

The decay function's second argument is the position's own duration. The call site passes the global maximum instead, so a short lock does not reach zero when its own `end` is reached. `getPastTotalSupply` in the report has the same mistake. This reduction shows it on `getVotingPowerAtBlock`, which is what the reward split reads.

## Preconditions

- One position is locked for 7 days and one for 365 days, for the same amount, from the same start.
- The query time is the short lock's `end`. The function takes that timestamp as an argument, the same way a checkpoint view takes a block time. No clock warp is required.

## Attack walkthrough

1. The attacker locks 365e18 for 7 days. The honest locker locks 365e18 for 365 days.
2. 100 RWA is funded.
3. Both powers are read at t = 7 days.
4. The buggy total time is 365 days, so both powers are 358e18.
5. The fixed total time for the attacker is 7 days, so that power is 0.
6. The reward split pays 50 RWA to the expired lock.

## Diagrams

```mermaid
flowchart TD
    A["7-day lock and 365-day lock post the same amount"] --> B["Query at the 7-day expiry"]
    B --> C["VULN totalTime is 365 days"]
    C --> D["Expired lock still has 358e18 votes"]
    D --> E["Expired lock takes 50 of 100 RWA"]
    B --> F["Control uses lock end minus start and the expired lock has 0 votes"]
```

## Impact

A user whose minimum lock has already ended keeps the voting power of a nearly full-length lock and collects half of a reward that should have gone entirely to the active year lock. The stolen amount in this run is 50 RWA.

## Remediation

Pass `lock.end - lock.start` as `totalTime`, which is the report's diff and the control function. At expiry that power is 0, so the year lock would take the full 100 RWA.

## Fix

**Decay voting power over the lock's own duration.** `getVotingPowerAtBlock` passes
`position.end - position.start` as `totalTime` instead of `MAX_LOCK`, the change Pashov
recommends for C-08. `MAX_LOCK` stays the divisor, so a lock still gets voting power in
proportion to its length. Nothing else changes: the storage layout, the interface and
`calculateExpectedBalanceAfterDecay` are as before.

```diff
     function getVotingPowerAtBlock(address user, uint256 blockTime) public view returns (uint256) {
         Lock memory position = locks[user];
+        uint256 totalTime = position.end - position.start; // FIX: decay over the position's own duration, not maxLockDuration
         uint256 timeElapsed = blockTime - position.start;
-        uint256 totalTime = MAX_LOCK;
-        return calculateExpectedBalanceAfterDecay(position.amount, totalTime, timeElapsed, MAX_LOCK); // @> VULN: totalTime is maxLockDuration, not position.end - position.start
+        return calculateExpectedBalanceAfterDecay(position.amount, totalTime, timeElapsed, MAX_LOCK);
     }
```

**Why it stops the exploit.** The attack needs the 7-day lock to keep votes at its own expiry.
With the fix `totalTime` is 7 days and `timeElapsed` is 7 days, so the decay returns 0 instead of
358e18. The year lock still has 358e18. `distribute()` would pay the expired lock 0 and the year
lock all 100 RWA. The run requires the two powers to be equal, so that `require` reverts with
`expired lock matches a year lock`, the whole run is rolled back, and the sink holds 0 RWA.
Replaying the same locks after the revert gives powers of 0 and 358e18 and a 0 / 100 RWA split.

**Provenance.** This is Pashov Audit Group's recommendation for C-08 in the 2025-05-06 Regnum
Aurum review: use `lock.end - lock.start` as `totalTime`. There is no public fix commit to compare
against. The 2025-05-06 report is no longer in `pashov/audits` (only later Regnum Aurum reviews
are), and the `RegnumAurumAcquisitionCorp/contracts` repository is private. The report says
`getPastTotalSupply` has the same mistake. This reduction has no total-supply view, so there is
nothing else to change. One deviation is a matter of form. The corrected `totalTime` is declared one line
earlier, before `timeElapsed`. Left in place, the patched function would be identical to the
PoC's `getVotingPowerFixed` reference, and the via-IR optimizer would merge the two, so the
Playground could not show the fixed line executing. The result is the same for every input.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re.sol](patch/src/test/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re.sol);
[test/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re_patch.sol](test/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_expired_min_lock_takes_half_the_reward` (control, original code) | PASS: both powers 358e18, 50 RWA to the sink, the year lock gets only 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expired lock matches a year lock`; 0 RWA to the sink; replayed, powers are 0 and 358e18 and the year lock gets 100 RWA |
| `test_patched_votingPowerDecaysOverOwnDuration` (functionality) | PASS: the 7-day lock has 7e18 votes at start, 4e18 after 3 days and 0 at expiry; the year lock has 365e18, then 358e18; matches `getVotingPowerFixed` at every point; a live 14-day lock gets 100 × 7/365 RWA; two equal year locks split 50/50 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed checkpoint. "Go to the fix" stops on the `totalTime` line, where the
attacker's lock now decays over its own 7 days.

## How to reproduce

```bash
cd 66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re_exp
forge test -vv
```

`test_exploit_expired_min_lock_takes_half_the_reward` asserts a zero fixed power, equal buggy powers, and a 50 RWA payout. `test_control_actual_duration_gives_the_reward_to_the_year_lock` asserts the fixed query is 0 for the short lock.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- The call is quoted in the finding. `calculateExpectedBalanceAfterDecay` is not pasted there, so the reduction uses linear decay over `totalTime` scaled by `maxLockDuration`, which is what makes an expired short lock stay nonzero when `totalTime` is the maximum.
