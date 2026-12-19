# DYAD — initialize credits lastXP and drops the elapsed bonus

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov.md -->
<!-- date: 2024-09 -->

## Key info

| | |
|---|---|
| **Protocol** | DYAD |
| **Finding** | Pashov Dyad security review H-02, AuditVault 41689 |
| **Vulnerable code** | `DyadXPv2.initialize` |
| **Harm** | An existing note is credited 1e18 XP. The fair total is 1e18 + 1e25. The position reward pays 1e18 and leaves 1e25 unpaid. |
| **Chain** | local synthetic |

## TL;DR

`initialize` sets `totalXP` to `noteData[i].lastXP`. It does not call `_computeXP`, so the bonus accrued since `lastAction` is dropped. On this replay block the timestamp is 1 and `lastAction` is 0, so one second of the audited formula is due. `lastXP` is 1e18, the rate is 1e25, and the fair total is 1e18 + 1e25. The stored total is 1e18. A position reward of `timeDiff * rewardsRate * liquidity * xp` pays 1e18. The control stores `_computeXP` and pays 1e18 + 1e25.

## The vulnerable code

```solidity
// @> VULN: totalXP copies lastXP and drops the elapsed bonus
noteData[i] = NoteXPData({
    lastAction: uint40(block.timestamp),
    keroseneDeposited: uint96(kerosene.id2asset(i)),
    lastXP: noteData[i].lastXP,
    totalXP: noteData[i].lastXP,
    dyadMinted: dyad.mintedDyad(i)
});
```

`_computeXP` is the formula the report quotes. With `totalXP == 0` the accrual modifier is 1e18, the adjusted rate is 1e25, and the bonus is the deposited kerosene. The return is `lastXP + elapsed * 1e25`.

## Root cause

The upgrade rewrites each note and copies `lastXP` into `totalXP`. The elapsed bonus is a separate term in `_computeXP`. Skipping that call freezes the note at its last checkpoint.

## Preconditions

One existing note. `lastAction` is 0, `lastXP` is 1e18, kerosene deposited is 1e18, minted DYAD is 0, and the previous `totalXP` is 0. The block timestamp is 1, which is the anvil header this replay uses. No warp is applied inside `run()`. The report's worked example uses 10000 seconds and gets 1e18 + 1e29. The same formula for the one second available here is 1e18 + 1e25.

## Attack walkthrough

1. The existing note is seated and `_computeXP` is previewed. Elapsed time is 1. The fair total is 1e18 + 1e25.
2. The reward pool is funded with that fair total.
3. `initialize` writes `totalXP: noteData[i].lastXP`. The stored total is 1e18.
4. The position reward uses that stored total and pays 1e18.
5. 1e25 XP remains in the pool.

The control calls `_computeXP` before the write, stores that total, and the same reward pays 1e18 + 1e25.

## Diagrams

```mermaid
flowchart TD
    A["Existing note lastXP is 1e18 and lastAction is 0"] --> B["Block timestamp is 1 so one second has elapsed"]
    B --> C["Fair _computeXP is 1e18 plus 1e25"]
    C --> D["VULN: initialize stores lastXP as totalXP"]
    D --> E["Position reward pays 1e18"]
    E --> F["1e25 XP stays unpaid"]
```

## Impact

The note's XP is 1e25 short of the formula. The position reward, which multiplies XP by time, rate, and liquidity, pays 1e18 instead of 1e18 + 1e25. The next accrual also starts from the short total, so later rewards stay low. The fixed initialize pays the full fair amount.

## Remediation

Before writing the note, set `uint256 totalXP = _computeXP(noteData[i])` and store that value in the `totalXP` field.

## Fix

**Checkpoint the elapsed bonus into totalXP.** `initialize` calls `_computeXP` on the existing note and stores that value in `totalXP`. `lastXP`, the other fields, the storage layout, and the external interface stay as they are. `DyadXPv2Fixed` is not changed.

```diff
         initialized = true;
         uint256 dnftSupply = 1;
         for (uint256 i = 0; i < dnftSupply; ++i) {
-            // @> VULN: totalXP copies lastXP and drops the elapsed bonus
+            // FIX: credit the elapsed bonus, not only lastXP
+            uint256 totalXP = _computeXP(noteData[i]);
             noteData[i] = NoteXPData({
                 lastAction: uint40(block.timestamp),
                 keroseneDeposited: uint96(kerosene.id2asset(i)),
                 lastXP: noteData[i].lastXP,
-                totalXP: noteData[i].lastXP,
+                totalXP: totalXP,
                 dyadMinted: dyad.mintedDyad(i)
             });
         }
```

**Why it stops the exploit.** The note's `lastAction` is 0 and the block timestamp is 1, so `_computeXP` returns 1e18 + 1e25. The patched write stores that total. `run()` still requires the stored total to equal `lastXP` (1e18), so it reverts with `credited` before `claimPositionReward`. The revert rolls the mint and the note write back: the holder and the pool both hold 0 XP, and the note's `totalXP` stays 0. Called on its own, the same `initialize` stores 1e18 + 1e25 and `claimPositionReward` pays that full amount, leaving the pool empty.

**Provenance.** This is the change recommended in Pashov H-02 ([Dyad security review](https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md)). The report has no client response. Review commit `973cb961198890449e0a80b4be4065dccff0abc0` still copies `lastXP`. Commit `761e069` ("fix init") is the edit that started writing `lastXP` into `totalXP`; it is not a fix of this finding. `src/staking/DyadXPv2.sol` is not on the repository's main branch.

**Verified with Foundry.** The patched copy is [patch/src/test/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov.sol](patch/src/test/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov.sol). [test/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov_patch.sol](test/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov_patch.sol) runs the same `Exploit` against it.

```bash
cd 41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_existing_note_drops_elapsed_xp` (control, original code) | PASS: stored total 1e18, fair XP 1e18 + 1e25, reward pays 1e18, pool keeps 1e25 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `credited`; holder and pool hold 0; note `totalXP` stays 0 |
| `test_patched_initializeCreditsElapsedBonus` (honest initialize) | PASS: stored total and the position reward are 1e18 + 1e25, pool ends at 0, a second `initialize` reverts with `init` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `initialize`. "Go to the fix" stops on the `_computeXP` call that now supplies `totalXP`.

## How to reproduce

```bash
cd 41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md
- Review commit: https://github.com/DyadStablecoin/contracts/tree/973cb961198890449e0a80b4be4065dccff0abc0
- Vulnerable function: `src/staking/DyadXPv2.sol` `initialize`
