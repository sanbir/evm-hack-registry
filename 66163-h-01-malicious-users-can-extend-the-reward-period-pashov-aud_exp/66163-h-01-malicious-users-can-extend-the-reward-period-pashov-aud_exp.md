# Regnum Aurum: one token of rewards stretches the gauge cycle

> **Vulnerability classes:** `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Stakers earn less than 1 token per second over the original 6 days, and the stream promises more than the contract holds |
| **Vulnerable contract** | `GaugeRewardDistributor._handleRewardNotification` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Mid-cycle notify divides leftover by a full duration and pushes periodFinish out |

## TL;DR

Anyone may notify rewards. Mid-cycle, the update sets `rate = (amount + leftover) / DURATION` and `periodFinish = getNextCycleStart() + DURATION`. A cycle with 6 days left and a rate of 1 token per second is diluted by a 1-token notify. The rate falls below 1 per second, the finish moves later, and the new rate times the new window is larger than the tokens in the contract.

## The vulnerable code

```solidity
uint256 remaining = rd.periodFinish - timestamp;
uint256 leftover = remaining * rd.rate;
rd.rate = (amount + leftover) / DURATION;
rd.periodFinish = getNextCycleStart() + DURATION; // @> VULN: finish jumps to the next cycle plus a full duration, and the rate above was divided by DURATION rather than the time left
```

`DURATION` is 7 days. The recommended change divides by `remaining` and does not move `periodFinish`.

## Preconditions

- A cycle is already running: rate is 1e18 per second and `periodFinish` is 6 days ahead.
- The contract holds `6 days * 1e18` of the reward token, which is the unstreamed leftover.
- The caller notifies 1e18 more. No role gates the call.

## Attack walkthrough

1. Seed the live cycle. Leftover is 518400e18.
2. Notify 1e18. The else branch runs because `timestamp < periodFinish`.
3. The new rate is `(518401e18) / 7 days`, which is below 1e18 per second.
4. `periodFinish` becomes the next week boundary plus 7 days, later than the old finish.
5. A staker's payout over the original 6 days is `newRate * 6 days`, less than the old 518400e18.
6. `newRate` times the new remaining time is greater than the token balance, so the stream is short.
7. The control divides by the 6 days still left and leaves `periodFinish` unchanged. The rate rises slightly and the obligation matches the balance aside from division dust.

## Diagrams

```mermaid
flowchart TD
    A["Cycle has 6 days left at 1 token per second"] --> B["Anyone notifies 1 token"]
    B --> C["VULN: rate is leftover plus amount over 7 days"]
    C --> D["periodFinish moves to the next cycle plus 7 days"]
    D --> E["Stakers earn less over the original 6 days"]
    D --> F["Promised rewards exceed the token balance"]
    B --> G["Control divides by the 6 days still left"]
    G --> H["Finish stays put and the stream covers the balance"]
```

## Impact

A one-token deposit, which any user can make, cuts the reward rate for the current cycle and extends the period. Stakers receive less per second over the 6 days that were already funded, and the stored rate run out to the new finish accounts for more tokens than the distributor holds.

## Fix

**Spread a mid-cycle notify over the time left and keep periodFinish.** In the mid-cycle branch of
`_handleRewardNotification` the new rate is `(amount + leftover) / remaining` instead of
`/ DURATION`. The division is one assembly statement, `(amount + leftover) / remaining`, and the
line that moved `periodFinish` to `getNextCycleStart() + DURATION` is gone. The new-cycle branch,
the storage layout and the interface are unchanged.

```diff
             uint256 leftover = remaining * rd.rate;
             rateBefore = rd.rate;
             leftoverBefore = leftover;
-            rd.rate = (amount + leftover) / DURATION;
-            rd.periodFinish = getNextCycleStart() + DURATION; // @> VULN: finish jumps to the next cycle plus a full duration, and the rate above was divided by DURATION rather than the time left
+            uint256 spread;
+            assembly ("memory-safe") { spread := div(add(amount, leftover), remaining) }
+            rd.rate = spread;
+            // FIX: periodFinish is not moved; a mid-cycle notify cannot stretch the cycle
         }
     }
```

**Why it stops the exploit.** The attack notifies 1 token while 6 days of a 1-token-per-second
cycle remain. On the original code the rate falls to `518401e18 / 7 days` (about 0.857e18 per
second) and `periodFinish` moves from 518401 to 1209600, so the stream promises more than the
518401e18 the contract holds. With the fix the same notify gives
`518401e18 / 518400 s` = 1000001929012345679 wei per second, `periodFinish` stays at 518401, and
the stream to the finish is 518400999999999999993600 wei, 6400 wei of division dust below the
balance. The exploit's own check `require(newRate < oldRate, "rate not diluted")` therefore
reverts and the whole run is rolled back: no cycle is stored and the distributor holds nothing.

**Provenance.** This is Pashov Audit Group's recommendation for H-01 (divide by `remaining` and
delete the `periodFinish` update), applied as written. The linked report
(`team/md/RegnumAurum-security-review_2025-05-06.md` in pashov/audits) now returns 404 and the
Regnum Aurum contracts repository is private, so no protocol fix commit or response could be
checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud.sol](patch/src/test/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud.sol);
[test/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud_patch.sol](test/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_tiny_notify_dilutes_and_extends` (control, original code) | PASS: rate `518401e18 / 7 days` (below 1e18), `periodFinish` later than before, obligation above the balance |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `rate not diluted`; the same seed + notify gives rate 1000001929012345679, `periodFinish` 518401 (unchanged), obligation 518400999999999999993600 below the 518401e18 held |
| `test_patched_notifyStartsCyclesAndTopsUp` (functionality) | PASS: a notify after the cycle starts a new 7-day cycle as before; a 2-day top-up with 4 days left gives 1.5e18 per second with the finish unchanged; ten 1-wei notifies never lower the rate or move the finish |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed distributor. "Go to the fix" stops on the division of the 1-token
deposit plus the 6 days still owed by the seconds left in the cycle.

## How to reproduce

```bash
cd 66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud_exp
forge test -vv
```

`test_exploit_tiny_notify_dilutes_and_extends` asserts the diluted rate, the longer finish, and the insolvent obligation. `test_control_rate_uses_remaining_time` asserts the finish is unchanged and the rate is leftover plus the new token divided by 6 days.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
