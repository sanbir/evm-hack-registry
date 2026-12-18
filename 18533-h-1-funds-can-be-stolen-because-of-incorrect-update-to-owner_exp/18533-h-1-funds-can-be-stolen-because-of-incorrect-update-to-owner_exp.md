# Y2K Carousel — a second rollover enlist points the index at the wrong queue slot

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-accounting

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner.md -->
<!-- date: 2023-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Y2K Earthquake (Carousel) |
| **Finding** | Sherlock 2023-03 H-1, AuditVault 18533 |
| **Vulnerable code** | `Carousel.enlistInRollover` writes `ownerToRollOverQueueIndex` after the if/else |
| **Harm** | 100e18 that is still booked as a rollover lock is withdrawn. The vault is short 100e18. |
| **Chain** | local synthetic (audited index update) |

## TL;DR

`enlistInRollover` updates an existing queue item in place, then always sets `ownerToRollOverQueueIndex[receiver] = rolloverQueue.length`. That length is the next 1-based slot, not the caller's slot. `notRollingOver` then reads whatever item sits at the tail. If the tail is another user on a different epoch, the lock check does not apply, and `withdraw` pays out assets the queue still records as locked.

In this reduction the attacker enlists 100e18 on epoch 1, a filler enlists 1e18 on epoch 2, and the attacker enlists again. The index moves from 1 to 2. Withdrawing epoch 1 pays the attacker 100e18. Queue slot 0 still says 100e18 is locked for epoch 1. Victim shares (100e18) plus filler shares (1e18) plus that queue entry (100e18) exceed the cash left in the vault (101e18) by exactly 100e18.

The control writes the index only inside the `else` that pushes a new item. The same second enlist leaves the index at 1, and `withdraw` reverts. The attacker receives 0 and the vault still holds 201e18.

## The vulnerable code

The assignment is the audited line. It runs for a brand-new enlist and for an update.

```solidity
if (ownerToRollOverQueueIndex[msg.sender] != 0) {
    uint256 index = ownerToRollOverQueueIndex[msg.sender] - 1;
    rolloverQueue[index].assets = amount;
    rolloverQueue[index].epochId = epoch;
} else {
    rolloverQueue.push(QueueItem({assets: amount, receiver: msg.sender, epochId: epoch}));
}
// @> VULN: existing rollovers are pointed at the last queue index.
ownerToRollOverQueueIndex[msg.sender] = rolloverQueue.length;
```

`notRollingOver` trusts that index:

```solidity
QueueItem memory item = rolloverQueue[ownerToRollOverQueueIndex[msg.sender] - 1];
if (item.epochId == epoch && (balanceOf[msg.sender][epoch] - item.assets) < amount) {
    revert AlreadyRollingOver();
}
```

The control moves the assignment into the `else` only, which is the fix merged in Y2K PR 128.

## Root cause

The mapping is 1-based (`getRolloverIndex` subtracts one). After the first enlist the attacker's index is 1 and queue slot 0 holds the 100e18 epoch-1 lock. The filler's enlist pushes slot 1 and the length becomes 2. The attacker's second enlist updates slot 0 correctly, then stores `2`. Slot 1 is the filler on epoch 2.

The epoch compare in `notRollingOver` is false, so the `AlreadyRollingOver` branch is skipped and the full balance is transferred out. The queue item at slot 0 is not cleared.

## Preconditions

The caller already has a rollover queue item, and at least one later item belongs to another epoch. No admin role is required. The amounts here are 100e18 locked, 1e18 filler, and 100e18 from a second depositor who never enlists.

## Attack walkthrough

1. The attacker deposits 100e18 into epoch 1 and enlists all of it. Index is 1.
2. The filler deposits 1e18 into epoch 2 and enlists. The queue length is 2.
3. A victim deposits 100e18 into epoch 1 and does not enlist. The vault holds 201e18.
4. The attacker calls `enlistInRollover` again for epoch 1 and 100e18. The index becomes 2.
5. `withdraw` of 100e18 on epoch 1 reads the filler's epoch and does not revert.
6. The attacker holds 100e18. Queue slot 0 still books 100e18 on epoch 1. Vault cash is 101e18, which is 100e18 short of the remaining claims.

On the fixed vault, step 4 leaves the index at 1 and step 5 reverts. Vault cash stays 201e18.

## Diagrams

```mermaid
flowchart TD
    A["Attacker enlists 100e18 on epoch 1 at index 1"] --> B["Filler enlists 1e18 on epoch 2 and the queue length becomes 2"]
    B --> C["Attacker enlists the same 100e18 again"]
    C --> D["VULN: ownerToRollOverQueueIndex is set to the queue length"]
    D --> E["notRollingOver reads the filler epoch-2 item and skips the lock"]
    E --> F["withdraw pays the attacker 100e18"]
    F --> G["Queue slot 0 still books 100e18 and the vault is short 100e18"]
```

## Impact

100e18 that the rollover queue still records as locked leaves the vault. The attacker is paid that 100e18. Counting the victim's 100e18 shares, the filler's 1e18 shares, and the untouched queue entry of 100e18, the vault's remaining 101e18 is short by 100e18.

## Remediation

Assign `ownerToRollOverQueueIndex[receiver] = rolloverQueue.length` only in the branch that pushes a new `QueueItem`. An update of an existing item must not change the index.

## Fix

**Set the rollover index only when a new queue item is pushed.** `enlistInRollover()` writes
`ownerToRollOverQueueIndex` inside the `else` that pushes a new `QueueItem`; the update branch
leaves it alone. Nothing else changes: same storage layout, same interface, no other line moves.
This is the fix Y2K merged in [Earthquake PR 128](https://github.com/Y2K-Finance/Earthquake/pull/128).

```diff
             rolloverQueue[index].epochId = epoch;
         } else {
             rolloverQueue.push(QueueItem({assets: amount, receiver: msg.sender, epochId: epoch}));
+            // FIX: only a new queue item sets the index; an update keeps the caller's own slot.
+            ownerToRollOverQueueIndex[msg.sender] = rolloverQueue.length;
         }
-        // @> VULN: existing rollovers are pointed at the last queue index.
-        ownerToRollOverQueueIndex[msg.sender] = rolloverQueue.length;
     }
```

**Why it stops the exploit.** The attack needs the second enlist to move the attacker's index
from 1 to the queue length, 2, so that the lock check reads the filler's epoch-2 item. With the
fix the second enlist updates queue slot 0 and the index stays 1. `withdraw(1, 100e18)` then
reads the attacker's own item (epoch 1, 100e18 booked), finds `100e18 - 100e18 < 100e18`, and
reverts `AlreadyRollingOver`. The revert unwinds `run()`: the attacker gets 0 and the vault keeps
all 201e18.

**Provenance.** The Sherlock recommendation (issue 2) and the change Y2K merged in PR 128 (merge
commit `4da8bba`) are the same: the assignment moves from after the if/else into the `else`
branch, and Sherlock's fix review ("Fix looks good") signed off on it. PR 128 also renames the queue's `assets` to
`shares` and changes other code; only the index move is adopted here. The patched file's
`VaultFixed` (the PoC's control contract) is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner.sol](patch/src/test/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner.sol);
[test/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner_patch.sol](test/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_buggy_index_withdraws_locked_100e18` (control, original code) | PASS: index moves 1 → 2, attacker withdraws 100e18, vault left with 101e18 and short 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `AlreadyRollingOver`; attacker 0, vault keeps 201e18, queue slot 0 still books 100e18 on epoch 1 |
| `test_patched_reEnlistUpdatesOwnSlotAndKeepsLock` (re-enlist) | PASS: index stays 1, queue length stays 2, filler is still the epoch-2 tail |
| `test_patched_enlistUpdateAndWithdrawUnlocked` (honest flow) | PASS: new enlist gets index 1, lowering it to 40e18 updates slot 0 in place, 60e18 withdraws and one more wei reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `AlreadyRollingOver` revert in
`withdraw`, reached because the index still names the attacker's own slot.

## How to reproduce

```bash
cd 18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner_exp
forge test -vv
```

`test_buggy_index_withdraws_locked_100e18` asserts the 100e18 payout and the 100e18 shortfall. `test_control_fixed_index_keeps_100e18_locked` asserts the withdraw reverts and the vault still holds 201e18.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner.md
- Sherlock contest: https://github.com/sherlock-audit/2023-03-Y2K-judging/issues/2
- Audited function: https://github.com/sherlock-audit/2023-03-Y2K/blob/main/Earthquake/src/v2/Carousel/Carousel.sol
- Fix: https://github.com/Y2K-Finance/Earthquake/pull/128
