# Zero Staking: full-exit unstake `delete`s the Staker struct and wipes non-zero `owedRewards`

> **Vulnerability classes:** reward-accounting, reward-theft, staking-exit
>
> **Reproduction:** A faithful minimal reproduction of the vulnerable `StakingERC20.unstake` path, with the vulnerable function reproduced VERBATIM (marked `@>`). Local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stakin.md -->

The harm is immediate and self-funded: a user who unstakes their **full** balance with `exit = true` gets their staked principal back, but the very same call `delete`s their `Staker` struct — zeroing an `owedRewards` balance that was never paid. In the reproduction the user forfeits **100 reward tokens** of already-accrued rewards.

## Root cause

On a full-balance unstake, the contract cleans up by deleting the caller's `Staker` record. When `exit = true`, it takes the branch that skips the owed-reward payout and falls straight through to the `delete`, which zeroes `owedRewards` even when it is non-zero:

```solidity
if (staker.amountStaked - amount == 0) {
    if (!exit) {
        // Non-exit full unstake pays out owed rewards first.
        uint256 owed = staker.owedRewards;
        if (owed > 0) rewardsToken.transfer(msg.sender, owed);
    }
    delete stakers[msg.sender]; // @> wipes owedRewards even when exit=true and owedRewards>0
} else {
    staker.amountStaked -= amount;
}
```

The original finding shows the same root cause in `StakingERC20.sol` (and identically in `StakingERC721.sol`):

```solidity
// In StakingERC20.sol
if (staker.amountStaked - amount == 0) {
    delete stakers[msg.sender];
}
```

`delete stakers[msg.sender]` resets every field of the struct — including `owedRewards` — with no transfer of those rewards. The accounting of what the protocol owed the user is destroyed rather than settled.

## Why it's exploitable here

- **Attacker-controlled input:** `exit` is a plain caller-supplied `bool`. The user picks the exact flag value that routes them past the payout and into the `delete`.
- **No guard:** the full-exit branch has no check that `owedRewards == 0` before deleting, and no unconditional settlement of pending rewards.
- **Who funds the loss:** the user funds their own loss — accrued rewards they had already earned are silently discarded on exit; the protocol keeps the un-disbursed reward tokens.
- **Systemic reach:** the identical pattern exists in both `StakingERC20.sol` and `StakingERC721.sol`, so every staker of either contract who fully exits with `exit = true` while owed rewards is affected.

## Attack path

```mermaid
flowchart TD
    A["User stakes 1000 tokens"] --> B["100 seconds elapse, owedRewards accrues to 100 tokens"]
    B --> C["User calls unstake(1000, exit=true)"]
    C --> D["_accrue credits owedRewards = 100"]
    D --> E["remaining stake is 0 and exit=true, payout branch skipped"]
    E --> F["delete stakers[msg.sender] zeroes owedRewards"]
    F --> G["User receives 1000 principal but 0 rewards, 100 tokens lost"]
```

## Marked-line walkthrough (Playground)

1. **Line 115** — `_accrue(msg.sender)` runs inside `unstake`, crediting the staker's `owedRewards` for the elapsed period (100 seconds × `1e18` = 100 tokens). At this point the struct correctly records the debt the protocol owes.
2. **Line 118** — `stakingToken.transfer(msg.sender, amount)` returns the full staked principal (1000 tokens) to the user. Principal is settled; only rewards remain outstanding.
3. **Line 120 (VULN)** — the full-exit branch `if (staker.amountStaked - amount == 0)` is entered with `exit = true`. The code skips the owed-reward payout (line 124) and falls through to `delete stakers[msg.sender]` (line 126), wiping the non-zero `owedRewards` — the 100 tokens of rewards are lost.

## PoC

```bash
cd 59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak_exp
forge test -vv
```

The exploit test asserts that after the vulnerable full-exit unstake the user gets 1000 principal tokens back but receives **0** reward tokens, leaving `100e18` of accrued `owedRewards` permanently lost; the fixed-variant control (`StakingERC20Fixed`, which pays owed rewards before `delete`) runs the same sequence and asserts the user is credited the full **100** reward tokens. Served at `/hacks/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak/`.

## Remediation

Settle `owedRewards` unconditionally before deleting the struct (or keep a separate owed-rewards record that the `delete` cannot touch):

```diff
 if (staker.amountStaked - amount == 0) {
-    if (!exit) {
-        // Non-exit full unstake pays out owed rewards first.
-        uint256 owed = staker.owedRewards;
-        if (owed > 0) rewardsToken.transfer(msg.sender, owed);
-    }
-    delete stakers[msg.sender];
+    // Always pay out owed rewards before deleting the struct.
+    uint256 owed = staker.owedRewards;
+    if (owed > 0) rewardsToken.transfer(msg.sender, owed);
+    delete stakers[msg.sender];
 } else {
     staker.amountStaked -= amount;
 }
```

Apply the same fix to `StakingERC721.sol`. If immediate transfer is undesirable (e.g. `unlockTime` has not passed), persist `owedRewards` in a mapping that survives the `Staker` deletion so it can be claimed later.

## Fix

**Keep the Staker struct on an exit so owedRewards survives for a later claim.** `unstake()` now
deletes the `Staker` struct only on a non-exit full unstake, right after the owed rewards are paid.
An `exit` takes the existing decrement branch instead: `amountStaked` goes down and `owedRewards`
stays on record. Storage layout, interface and the `StakingERC20Fixed` control contract are
unchanged; the `Exploit` makes the same calls, and only its harm marker is corrected (below).
This is the approach Zero shipped
([zModules commit 2557a39](https://github.com/zer0-os/zModules/commit/2557a3905791ef0390513453c72077e2d7b0ed25)).

```diff
         // Return the staked principal to the user.
         stakingToken.transfer(msg.sender, amount);
 
-        if (staker.amountStaked - amount == 0) {
-            if (!exit) {
-                // Non-exit full unstake pays out owed rewards first.
-                uint256 owed = staker.owedRewards;
-                if (owed > 0) rewardsToken.transfer(msg.sender, owed);
-            }
-            delete stakers[msg.sender]; // @> wipes owedRewards even when exit=true and owedRewards>0
+        if (staker.amountStaked - amount == 0 && !exit) {
+            // Non-exit full unstake pays out owed rewards first.
+            uint256 owed = staker.owedRewards;
+            if (owed > 0) rewardsToken.transfer(msg.sender, owed);
+            delete stakers[msg.sender]; // nothing is staked or owed any more
         } else {
+            // FIX: an exit only lowers amountStaked; owedRewards stays in the struct to claim later
             staker.amountStaked -= amount;
         }
     }
```

In the `Exploit`, the LOST-REWARDS marker now counts the rewards actually wiped instead of the
`pendingRewards` snapshot taken before `unstake` (which it minted whatever happened):

```diff
-        // Non-fund self-loss harm: mint a MARKER equal to the lost rewards to SINK.
-        marker.mint(SINK, lostRewards);
+        // Non-fund self-loss harm: mint a MARKER to SINK for the rewards actually wiped
+        // (owed before the unstake, minus what is still on record, minus what was paid).
+        (, uint256 stillOwed, ) = staking.stakers(address(this));
+        marker.mint(SINK, lostRewards - stillOwed - rewardsReceived);
```

**Why it stops the exploit.** The loss came from `unstake(1000e18, true)` reaching
`delete stakers[msg.sender]` with `owedRewards = 100e18`. With the fix the full exit skips the
delete branch: the user still gets the 1000e18 principal back, `amountStaked` drops to 0, and
`owedRewards` stays at 100e18 while the reward tokens stay in the contract. A later
`unstake(0, false)` pays the 100e18 and only then deletes the struct. As in Zero's contract, an
exit does not pay rewards in the same call; it no longer discards them. The marker reads
100e18 - 0 - 0 = 100e18 on the original code and 100e18 - 100e18 - 0 = 0 on the patched code.

**Provenance.** Quantstamp suggested either paying the rewards at once (when unlocked) or keeping
a record of owed rewards that the delete cannot wipe. Zero marked the finding Fixed in
[2557a39](https://github.com/zer0-os/zModules/commit/2557a3905791ef0390513453c72077e2d7b0ed25)
(the second listed commit, f4b922d, only adjusts a test): `unstake()` no longer deletes the
struct, an exit snapshots `owedRewards` and decrements `amountStaked`, and `_baseClaim` deletes
the struct only when nothing is staked and nothing is owed. The PoC's minimal double has no
separate `claim()`, so the patch keeps its non-exit full-unstake path (pay, then delete) and sends
an exit to the existing decrement branch. The Remediation above (and the PoC's `StakingERC20Fixed`)
show the other option, an immediate payout on exit. Zero did not ship that one: in its contract
an exit skips the `_onlyUnlocked` check, so paying there would release rewards before the lock
ends, while the kept `owedRewards` are paid by the lock-checked claim.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak.sol](patch/src/test/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak.sol);
[test/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak_patch.sol](test/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak_patch.sol)
runs the same attack against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_loss_of_pending_reward_on_exit_unstake` (control, original code) | PASS: 1000e18 principal returned, 0 of the 100e18 owed rewards received |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: principal returned, `owedRewards` still 100e18, reward pool still 1,000,000e18, LOST-REWARDS marker 0; a later `unstake(0, false)` pays the user 100e18 |
| `test_patched_fullUnstakePaysRewards` (normal full unstake) | PASS: 1000e18 principal and 100e18 rewards paid, struct deleted |
| `test_patched_partialThenFullExitKeepsAllRewards` (two exits, then a claim) | PASS: 50e18 + 30e18 kept across the exits, all 80e18 paid by the later claim |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `StakingERC20`. "Go to the fix" stops on the decrement branch the
exit now takes, which leaves `owedRewards` at 100e18. The LOST-REWARDS marker reads 100 on the
vulnerable run and 0 on the patched run.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stakin.md
- Quantstamp report (Zero Staking): https://certificate.quantstamp.com/full/zero-staking/40ffa176-7b8d-43ec-a7e2-29732c12f21e/index.html
- Fix commits: `2557a3905791ef0390513453c72077e2d7b0ed25`, `f4b922d5ddddb0b13753ad32bbcc5edb58aa27e7`
