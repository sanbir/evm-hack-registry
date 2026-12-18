# Y2K Earthquake — earlier rollover-queue users can grief later users (permanent rollover DoS)

> **Vulnerability classes:** vuln/dos/griefing · vuln/logic/state-desync
>
> **Reproduction:** the test deploys the REAL audited `Carousel` (which is `VaultV2` + a
> standard OpenZeppelin `ERC1155`) — no protocol logic is mocked. Only the opaque
> underlying and emissions tokens are minimal real ERC-20s. It fills the real rollover
> queue in the audited order and drives the real `mintRollovers` / `delistInRollover`
> functions to permanently strand a later user's funds.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh.md -->

## Root cause

Audited source: `sherlock-audit/2023-03-Y2K` @ `93e3994`, file
[`Earthquake/src/v2/Carousel/Carousel.sol`](https://github.com/sherlock-audit/2023-03-Y2K/blob/main/Earthquake/src/v2/Carousel/Carousel.sol),
vendored here at [`src/src/v2/Carousel/Carousel.sol`](src/src/v2/Carousel/Carousel.sol).

`mintRollovers(epochId, operations)` tracks how far the queue has been processed with a
single index, `rolloverAccounting[epochId]`, and starts each call at that index:

```solidity
uint256 index = rolloverAccounting[_epochId];   // processed cursor
...
if (executions > 0) rolloverAccounting[_epochId] = index;
```

`delistInRollover(owner)` removes a queue entry with a **swap-and-pop**: it moves the
LAST queued user into the removed slot and shrinks the array:

```solidity
rolloverQueue[index] = rolloverQueue[length - 1]; // last user overwrites removed slot
rolloverQueue.pop();
ownerToRollOverQueueIndex[rolloverQueue[index].receiver] = index + 1;
```

The cursor and the swap-and-pop are never reconciled. A user who has already been
processed (so the cursor sits *above* their index) can delist; the last, not-yet-
processed user is swapped *below* the cursor. The next `mintRollovers` begins at the
stale cursor, computes `operations = length - index == 0`, and silently skips the
shifted user — who can never be rolled over for that epoch.

The fix (Y2K [PR #127](https://github.com/Y2K-Finance/Earthquake/pull/127)) reworks the
queue bookkeeping so a delist can no longer leave an unprocessable entry.

## Reproduction (real numbers)

`relayerFee = 1e18`, `depositFee = 0`. Alice and Bob each deposit `10e18` into epoch 1
and enlist for rollover, giving queue `[Alice(idx0), Bob(idx1)]`. Epoch 1 resolves as a
winner with `claimTVL = 2 x finalTVL`.

1. `mintRollovers(2, 1)` — Alice (index 0) is rolled into epoch 2 (mints `10e18 - 1e18 =
   9e18` new-epoch shares); `rolloverAccounting[2]` advances to `1`.
2. Alice calls `delistInRollover(Alice)` — swap-and-pop moves Bob into index 0 and pops
   the array to length `1`; `rolloverAccounting[2]` stays `1`.
3. `mintRollovers(2, 100)` — `index (1) == length (1)` => `operations = 0`; the loop never
   runs.

**Harm:** Bob ends with `0` epoch-2 shares, his rollover entry still points at the old
(resolved) epoch, and his `10e18` remain stranded in epoch 1 — the rollover core
functionality is denied until a brand-new epoch is created, despite Bob having correctly
enlisted.

```mermaid
sequenceDiagram
    participant Alice as Alice (idx 0, earlier)
    participant Bob as Bob (idx 1, later)
    participant Vault as Carousel
    Alice->>Vault: enlistInRollover (queue=[Alice,Bob])
    Bob->>Vault: enlistInRollover
    Note over Vault: epoch resolves<br/>claimTVL = 2x finalTVL
    Alice->>Vault: mintRollovers(next, 1)
    Note over Vault: Alice rolled<br/>rolloverAccounting = 1
    Alice->>Vault: delistInRollover(Alice)
    Note over Vault: swap-and-pop<br/>Bob -> idx 0, len = 1<br/>cursor stays 1
    Bob-->>Vault: mintRollovers(next, 100)
    Note over Vault: index(1) == length(1)<br/>operations = 0 -> Bob skipped
    Note over Bob: 0 new-epoch shares<br/>10e18 stranded
```

## Fix

**Zero a delisted rollover entry in place instead of swap-and-popping the queue.**
`delistInRollover()` sets the owner's `QueueItem` to `assets = 0, epochId = 0` and leaves it in
`rolloverQueue`; `mintRollovers()` skips entries with zero assets; a new view,
`isEnlistedInRolloverQueue()`, treats a zeroed entry as delisted (used by `delistInRollover()` and
the `notRollingOver` modifier). `enlistInRollover()` writes `ownerToRollOverQueueIndex` only when it
pushes a new entry. Storage layout is unchanged, no function is removed, and the only addition to
the interface is the new view. This is the fix Y2K shipped
([Earthquake PR #127](https://github.com/Y2K-Finance/Earthquake/pull/127)).

```diff
             rolloverQueue.push(
                 QueueItem({
                     assets: _assets,
                     receiver: _receiver,
                     epochId: _epochId
                 })
             );
+            // index will allways be higher than 0
+            ownerToRollOverQueueIndex[_receiver] = rolloverQueue.length;
         }
-        ownerToRollOverQueueIndex[_receiver] = rolloverQueue.length;
 
         emit RolloverQueued(_receiver, _assets, _epochId);
     }
 ...
     function delistInRollover(address _owner) public {
-        // check if user has already queued up a rollover
-        if (ownerToRollOverQueueIndex[_owner] == 0) revert NoRolloverQueued();
+        // @note
+        // its not possible for users to delete the QueueItem from the array because
+        // during rollover, earlier users in rollover queue, can grief attack later users by deleting their queue item
+        // instead we just set the assets to 0 and the epochId to 0 as a flag to indicate that the user is no longer in the queue
+
+        // check if user is enlisted in rollover queue
+        if (!isEnlistedInRolloverQueue(_owner)) revert NoRolloverQueued();
         // check if sender is approved by owner
         if (
             msg.sender != _owner &&
             isApprovedForAll(_owner, msg.sender) == false
         ) revert OwnerDidNotAuthorize(msg.sender, _owner);
 
-        // swich the last item in the queue with the item to be removed
+        // set assets to 0 but keep the queue item
         uint256 index = getRolloverIndex(_owner);
-        uint256 length = rolloverQueue.length;
-        if (index == length - 1) {
-            // if only one item in queue
-            rolloverQueue.pop();
-            delete ownerToRollOverQueueIndex[_owner];
-        } else {
-            // overwrite the item to be removed with the last item in the queue
-            rolloverQueue[index] = rolloverQueue[length - 1];
-            // remove the last item in the queue
-            rolloverQueue.pop();
-            // update the index of prev last user ( mapping index is allways array index + 1)
-            ownerToRollOverQueueIndex[rolloverQueue[index].receiver] =
-                index +
-                1;
-            // remove receiver from index mapping
-            delete ownerToRollOverQueueIndex[_owner];
-        }
+        rolloverQueue[index].assets = 0;
+        rolloverQueue[index].epochId = 0;
     }
 ...
         while ((index - prevIndex) < (_operations)) {
-            // only roll over if last epoch is resolved
-            if (epochResolved[queue[index].epochId]) {
+            // only roll over if last epoch is resolved and user rollover position is valid
+            if (epochResolved[queue[index].epochId] && queue[index].assets > 0) {
 ...
+    /** @notice returns is user is enlisted in the rollover queue
+     * @param _owner address of the user
+     * @return bool is user enlisted in the rollover queue
+     */
+    function isEnlistedInRolloverQueue(address _owner)
+        public
+        view
+        returns (bool)
+    {
+        if (ownerToRollOverQueueIndex[_owner] == 0) {
+            return false;
+        }
+        return rolloverQueue[getRolloverIndex(_owner)].assets != 0;
+    }
 ...
     ) {
-        if (ownerToRollOverQueueIndex[_receiver] != 0) {
+        if (isEnlistedInRolloverQueue(_receiver)) {
             QueueItem memory item = rolloverQueue[getRolloverIndex(_receiver)];
```

**Why it stops the exploit.** The grief needs Alice's delist to move Bob from index 1 to index 0,
below the `rolloverAccounting[2] = 1` cursor. With the fix, no entry ever moves: Alice's entry is
zeroed at index 0, the queue keeps length 2, and Bob stays at index 1. The next
`mintRollovers(2, 100)` starts at the cursor, reaches Bob and rolls his 10e18 over (9e18 epoch-2
shares after the 1e18 relayer fee); the relayer is paid only for Bob. In the PoC's exploit run,
`require(vault.getRolloverQueueLenght() == 1, "queue not shrunk")` now reverts, so the run is
rolled back and Bob is never stranded.

**Provenance.** The delist, `mintRollovers`, `isEnlistedInRolloverQueue` and modifier changes are
PR #127's commits [e8fdd85](https://github.com/Y2K-Finance/Earthquake/commit/e8fdd8578190424e8ad1036b2e49ecd4e3388ea1)
and [1d1ac0a](https://github.com/Y2K-Finance/Earthquake/commit/1d1ac0a3411208cc7a3a7d4668ff123bffb2ff21)
(the second keeps `enlistInRollover` on `ownerToRollOverQueueIndex != 0`, so a re-enlist reuses the
old slot and creates no duplicate entry). The `enlistInRollover` index change comes from the fix for
Sherlock issue #2 (PR #128), which was merged into PR #127 before it landed. It is kept here because
after this fix a re-enlist following a delist goes through the update branch, which would otherwise
point the owner's index at the queue's last entry. Left out as unrelated to this bug: the admin
`cleanUpRolloverQueue()` that later compacts zeroed entries, the `getRolloverBalance` →
`getRolloverPosition` rename, the move of `_calculateFeePercent` and comment-only edits. The
Sherlock recommendation (start/end indexes plus a processed-flag mapping) was not what the protocol
shipped.

**Verified with Foundry.** The patched copy of the PoC's synthetic file is
[patch/src/test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh.sol](patch/src/test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh.sol);
[test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_patch.sol](test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_patch.sol)
runs the same `Exploit` against it and replays the grief step by step on the patched `Carousel`.

```bash
cd 18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `testEarlierUserGriefsLaterUserRollover` (control, original code) | PASS: Bob ends with 0 epoch-2 shares, 10e18 left in epoch 1, cursor stuck at 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `queue not shrunk`; nothing recorded, queue untouched |
| `test_patched_laterUserStillRolledOver` (same steps, patched code) | PASS: after Alice delists the queue keeps length 2; Bob gets 9e18 epoch-2 shares, 0 left in epoch 1, cursor 2, relayer paid 1e18 |
| `test_patched_delistedEntrySkippedAndReenlistWorks` (functionality) | PASS: a delisted middle entry is skipped (no shares, no fee), the user after it is rolled over, a second delist reverts, re-enlist reuses the same slot |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Carousel`. "Go to the fix" stops on the delist line that zeroes
Alice's entry instead of moving Bob.

## Run

```bash
_shared/run-poc/run_poc.sh 18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_exp -vvvvv
```

Expected: `[PASS] testEarlierUserGriefsLaterUserRollover`. The assertions in
[`test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_exp.sol`](test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_exp.sol)
verify Bob's zero new-epoch shares, his stuck old-epoch rollover pointer, his stranded
`10e18`, and that the relayer cannot advance the cursor past him.

## Sources

- [AuditVault finding #18534](https://github.com/Auditware/AuditVault/blob/main/findings/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh.md)
- [Sherlock 2023-03-Y2K issue #72](https://github.com/sherlock-audit/2023-03-Y2K-judging/issues/72)
- [Audited `Carousel.sol` @ 93e3994](https://github.com/sherlock-audit/2023-03-Y2K/blob/main/Earthquake/src/v2/Carousel/Carousel.sol)
- [Y2K fix PR #127](https://github.com/Y2K-Finance/Earthquake/pull/127)
