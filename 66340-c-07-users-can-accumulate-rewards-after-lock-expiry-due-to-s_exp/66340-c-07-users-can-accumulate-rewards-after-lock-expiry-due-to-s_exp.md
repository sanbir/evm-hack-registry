# Expired veRAAC locks keep earning rewards from a stale checkpoint

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 ether of reward tokens paid to a lock whose live power is 0 |
| **Vulnerable contract** | `VeRewards.getNewUserRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reward power is read at lastUserBlock |

## TL;DR

The user locks 1000 ether of power with `unlockTime` already behind the block timestamp, so `balanceOf` is 0. `getNewUserRewards` still multiplies the checkpoint at `lastUserBlock` by the new reward index and `claim` transfers the entire 1000 ether pool. The formula that uses `balanceOf` pays 0.

## Background

Pashov Audit Group's May 2025 Regnum Aurum review, finding C-07 (AuditVault 66340). `veRAACToken.getNewUserRewards` uses `balanceOfAt(user, uData.lastUserBlock)` and that checkpoint is not refreshed when the lock expires.

## The vulnerable code

```solidity
uint256 userPower = balanceOfAt(user, uData.lastUserBlock); // @> VULN: checkpoint power is used after the lock has expired
// FIX: userPower = balanceOf(user);
```

The change that removes the harm:

```diff
- uint256 userPower = balanceOfAt(user, uData.lastUserBlock);
+ uint256 userPower = balanceOf(user);
```

## Root cause

The reward product is checkpoint power times the increase in reward-per-token. The checkpoint is the power from before unlock. Live power is zero, so the same product with `balanceOf` is zero. Nothing in `claim` refreshes `lastUserBlock`.

## Preconditions

- A checkpoint at block 0 stores 1000 ether of power and `lastUserBlock` is 0.
- `unlockTime` is 0 and the block timestamp is 1, so the lock is expired.
- The reward index is 1e18 and the pool holds 1000 ether.

## Attack walkthrough

1. The user locks. Live `balanceOf` is 0.
2. Rewards are notified at 1e18 per unit of power.
3. `claim` reads power at block 0 and computes 1000 ether.
4. The pool transfers 1000 ether to the expired lock.
5. `currentRewards` on the same user is 0.

## Diagrams

```mermaid
flowchart TD
    A["Lock checkpoint at block 0 is 1000 ether"] --> B["Live balanceOf is 0 after unlock"]
    B --> C["VULN reward math reads the checkpoint"]
    C --> D["Claim transfers the 1000 ether pool"]
    B --> E["Control formula using balanceOf pays 0"]
```

## Impact

An expired locker drains 1000 ether that should have stayed in the pool for locks that still have voting power. The control formula pays that user nothing.

## Remediation

Use the current balance, which is 0 after `unlockTime`, instead of `balanceOfAt` at `lastUserBlock`.

## Fix

**Pay rewards on the lock's live power, not on the stale checkpoint.** `getNewUserRewards` now
takes `userPower` from `balanceOf(user)`, which is 0 once `unlockTime` has passed, instead of
`balanceOfAt(user, uData.lastUserBlock)`. Nothing else changes: storage layout and the external
interface are the same; the comment on the return line no longer marks it as vulnerable.

```diff
     function getNewUserRewards(address user, address token) public view returns (uint256) {
         UserRewardData memory uData = userRewardData[user][token];
-        uint256 userPower = balanceOfAt(user, uData.lastUserBlock);
-        // FIX: userPower = balanceOf(user);
+        uint256 userPower = balanceOf(user); // FIX: live power, 0 once the lock has expired
+        // (was balanceOfAt(user, uData.lastUserBlock), the stale checkpoint power)
         uint256 stored = rewardPerToken(token);
-        return userPower * (stored - uData.userRewardPerTokenPaid) / PRECISION; // @> VULN: checkpoint power is paid after expiry
+        return userPower * (stored - uData.userRewardPerTokenPaid) / PRECISION; // expired locks now earn 0
     }
```

**Why it stops the exploit.** The attack needs `claim` to price the expired lock at its
checkpoint power, 1000 ether. With the fix the power is the live `balanceOf`, which is 0 because
`unlockTime` (0) is behind the block timestamp, so the reward is 0 x 1e18 = 0 and `claim`
transfers 0 RWD. The exploit's own check `require(paid == 1000 ether, "stale rewards")` then
reverts and the run is rolled back: the pool keeps all 1000 RWD. A lock that has not expired
still earns its power times the reward index.

**Provenance.** Pashov's C-07 recommends an epoch-based reward calculation: start a new epoch on
each `notifyRewardAmount()` and compute each user's rewards against that epoch's
`lastDistributionBlock`. The original report is not in the `pashov/audits` repository (nor in its
git history) and the Regnum Aurum contracts repository is private, so the fix the protocol
shipped could not be checked. The PoC models no epochs, so the patch keeps the recommendation's
intent (pay only on power the lock still has) with the one-line change this write-up's
Remediation names: read the live balance.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s.sol](patch/src/test/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s.sol);
[test/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s_patch.sol](test/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_expired_lock_still_paid` (control, original code) | PASS: live power 0, 1000 ether paid, pool empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stale rewards`; pool keeps 1000 RWD, attacker gets 0; on the same state `claim` pays 0 while the checkpoint still reads 1000 ether |
| `test_patched_activeLockStillEarns` (rewards still work) | PASS: a lock with a week left earns 100 RWD on 100 ether of power at index 1e18; after `unlockTime` it earns 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the line that now reads the live
power, 0.

## How to reproduce

```bash
cd 66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Quoted function: `veRAACToken.getNewUserRewards`
