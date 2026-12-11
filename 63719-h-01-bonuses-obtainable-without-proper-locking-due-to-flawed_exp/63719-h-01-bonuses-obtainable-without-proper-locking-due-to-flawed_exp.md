# BOB Staking — Bonuses obtainable without proper locking

> **Vulnerability classes:** vuln/logic/wrong-condition · reward-theft · account-ownership

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed_exp.sol](test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `platform/pashov` · `wrong-condition` · `reward-theft` · `reward-accounting` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — max-lock bonus paid while stake remains unlocked |
| **Protocol** | BOB Staking + BonusWrapper |
| **Vulnerable code** | `BobStaking.stake` inconsistent-lock guard |
| **Bug class** | Wrong condition: only enforces lock match when stored `lockPeriod != 0` |
| **Finding** | Pashov BOB-Staking security review 2025-10-18 · #63719 |
| **Report** | [Pashov BOB-Staking review](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed.md) |
| **Status** | Audit finding — resolved per report. Reproduced as a reduced local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. First stake with `lockPeriod = 0` sets `unlockTimestamp = now` and stores `lockPeriod = 0`.
2. Second stake with a long lock period still passes the consistency check (guard requires stored lock ≠ 0).
3. `unlockTimestamp` is **not** updated on subsequent stakes.
4. `BonusWrapper` pays the long-lock bonus while the position remains unlocked.

---

## The vulnerable code

```solidity
// FIX: also reject when amountStaked > 0 && lockPeriod differs
if (stakers[receiver].lockPeriod != 0 && stakers[receiver].lockPeriod != lockPeriod) {
    // @> VULN: skipped entirely when stored lockPeriod == 0
    revert InconsistentLockPeriod();
}
```

---

## Root cause

Lock-period immutability is only enforced for non-zero prior locks. Zero is treated as "unset" even after a successful stake that already initialized unlock timing.

## Preconditions

- Bonus period still active.
- `lockPeriod = 0` is a valid allowed period.
- Reward owner has approved / funded the max bonus.

## Attack walkthrough

1. Stake 400 BOB via BonusWrapper with `lockPeriod = 0` (no bonus, unlocked).
2. Stake another 400 with `lockPeriod = 21 * 30 days`.
3. Wrapper pulls 800 BOB bonus and stakes total; BobStaking accepts without updating lock.
4. Position holds principal + free bonus while still unlocked.

## Diagrams

```mermaid
flowchart TD
    A["Stake 400 lockPeriod=0"] --> B["unlockTimestamp = now"]
    B --> C["Stake 400 with long lock"]
    C --> D["BonusWrapper pays 800 bonus"]
    D --> E["VULN: lock check skipped"]
    E --> F["unlockTimestamp not updated"]
    F --> G["Free bonus while unlocked"]
```

---

## Impact

`rewardOwner` is drained for lock bonuses without users committing capital to the advertised lock. Timing variants (dust long lock, then large add near expiry) amplify the theft.

## Fix

**Pin the lock period of any existing stake, including lockPeriod 0.** `BobStaking.stake()` now
also reverts `InconsistentLockPeriod` when the receiver already has a stake (`amountStaked > 0`)
and asks for a different lock period, so a `lockPeriod = 0` position can no longer be topped up
with the 21-month lock that earns the bonus. A top-up with the same lock period now restarts
`unlockTimestamp` for the whole position. The storage layout and the external interface are
unchanged.

```diff
-        // FIX: also reject when amountStaked > 0 && lockPeriod differs (even if stored is 0)
-        if (stakers[receiver].lockPeriod != 0 && stakers[receiver].lockPeriod != lockPeriod) { // @> VULN: skips check when existing lockPeriod == 0
+        // FIX: an existing stake (amountStaked > 0) pins its lockPeriod, including lockPeriod == 0
+        if ((stakers[receiver].lockPeriod != 0 && stakers[receiver].lockPeriod != lockPeriod) || (stakers[receiver].amountStaked > 0 && stakers[receiver].lockPeriod != lockPeriod)) {
             revert("InconsistentLockPeriod");
         }
 
         if (stakers[receiver].amountStaked > 0) {
-            // subsequent stake — unlockTimestamp NOT updated
+            stakers[receiver].unlockTimestamp = uint80(block.timestamp) + lockPeriod; // FIX: a top-up re-locks the whole position
         } else {
             stakers[receiver].lockPeriod = lockPeriod;
             stakers[receiver].unlockTimestamp = uint80(block.timestamp) + lockPeriod;
```

**Why it stops the exploit.** The attack's second stake asks for the 21-month lock on a position
that already holds 400 BOB with `lockPeriod = 0`. The new clause rejects it with
`InconsistentLockPeriod`; the revert unwinds `BonusWrapper`'s 800 BOB bonus pull and the whole
`run()`, so the reward owner pays no bonus and no stake is booked. The `unlockTimestamp` update
closes the timing variants the finding also lists (a dust stake left to expire, then a large
same-period top-up): the topped-up position is locked for a full period again.

**Provenance.** Pashov's recommendation for H-01: its `InconsistentLockPeriod` condition is used
verbatim, plus its second point, updating `unlockTimestamp` when an existing staker adds more. The
report marks the finding resolved in fixes-review commit `44842c6` of `bob-collective/bob-staking`,
but that repository is not public, so the code BOB shipped could not be compared.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed.sol](patch/src/test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed.sol);
[test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed_patch.sol](test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_bonus_without_locking` (control, original code) | PASS: 800 BOB bonus taken, 1,600 BOB staked with `lockPeriod` 0, position still unlocked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InconsistentLockPeriod`; nothing staked, no bonus taken |
| `test_patched_lockSwitchRevertsAndRewardPoolKept` (same two steps, separate reward owner) | PASS: the 400 BOB unlocked stake stays, the long-lock top-up reverts, the reward owner keeps all 10,000 BOB |
| `test_patched_longLockStakeGetsBonusAndLocks` (functionality) | PASS: a first 21-month stake of 400 gets the 800 bonus and is locked for 21 months |
| `test_patched_sameLockTopUpsWorkAndReLock` (functionality) | PASS: lockPeriod-0 top-ups still work; a same-lock top-up after expiry re-locks the position |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `BobStaking`. "Go to the fix" stops on the lock-period check that now
rejects the second stake.

## Sources

- [AuditVault finding #63719](https://github.com/Auditware/AuditVault/blob/main/findings/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed.md)
- [Pashov BOB-Staking security review 2025-10-18](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md)
