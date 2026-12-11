# KittenSwap: same-block delegation bricks the vote-move loop

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md -->

## Root cause

VotingEscrow._moveAllDelegates reuses the latest checkpoint on a same-block move (_findWhatCheckpointToWrite returns _nCheckPoints-1), so dstRepNew aliases dstRepOld and the verbatim copy loop pushes onto the array whose .length it re-reads each iteration; a second same-block delegation to the same delegatee grows the tokenId list without bound and runs out of gas, permanently bricking that delegation in-block (DoS of governance delegation / vote-move path)

```solidity
                require(
                    dstRepOld.length + ownerTokenCount <= MAX_DELEGATES,
                    "dstRep would have too many tokenIds"
                );
                // All the same
                for (uint i = 0; i < dstRepOld.length; i++) {
                    uint tId = dstRepOld[i];
                    dstRepNew.push(tId); // @> VULN (this line)
```

## Why it's exploitable here

VotingEscrow._moveAllDelegates reuses the latest checkpoint on a same-block move (_findWhatCheckpointToWrite returns _nCheckPoints-1), so dstRepNew aliases dstRepOld and the verbatim copy loop pushes onto the array whose .length it re-reads each iteration; a second same-block delegation to the same delegatee grows the tokenId list without bound and runs out of gas, permanently bricking that delegation in-block (DoS of governance delegation / vote-move path)

## Attack path

```mermaid
flowchart TD
  S0["Setup: per-owner delegated token list"]
  S1["Delegation move routine entry"]
  S2["Old destination checkpoint read"]
  S3["Same-block checkpoint reuse"]
  S4["Copy loop re-reads array length"]
  H["VotingEscrow._moveAllDelegates reuses the latest checkpoint "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L71** — Setup: per-owner delegated token list: Setup: each delegatee's set of delegated ve-NFT tokenIds is held in an owner-indexed mapping.
2. **L96** — Delegation move routine entry: _moveAllDelegates rebuilds the destination delegatee's checkpoint of delegated tokenIds on every delegation change.
3. **L110** — Old destination checkpoint read: The routine reads the delegatee's previous tokenId list (dstRepOld) as the basis for the new checkpoint.
4. **L133** — Same-block checkpoint reuse: On a same-block move the write index resolves to the latest checkpoint, so the new list aliases the old one instead of a fresh slot.
5. **L138** — Copy loop re-reads array length: The copy loop is bounded by dstRepOld.length and re-reads that length on every iteration.
6. **L140** — Aliased push grows unbounded: Root cause: because dstRepNew aliases dstRepOld, each push also grows the loop's own bound, so the array expands endlessly until gas is exhausted.
7. **L162** — Setup: register ve-NFT owner: Setup: a helper seeds ve-NFT ownership so a delegation can be performed in the reproduction.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Rebuild a reused same-block checkpoint from a snapshot of the old list.** `_moveAllDelegates`
now copies the previous tokenId list into memory, clears the checkpoint it is about to write, and
rebuilds it from that snapshot; `numCheckpoints` is set to the written index + 1 instead of being
incremented on every move. The same change is made on the source and the destination side.
Storage layout and the external interface are unchanged.

```diff
             if (srcRep != address(0)) {
                 uint32 srcRepNum = numCheckpoints[srcRep];
-                uint[] storage srcRepOld = srcRepNum > 0
+                uint[] memory srcRepOld = srcRepNum > 0 // FIX: snapshot the old list (it may be the slot rewritten below)
                     ? checkpoints[srcRep][srcRepNum - 1].tokenIds
                     : checkpoints[srcRep][0].tokenIds;
                 uint32 nextSrcRepNum = _findWhatCheckpointToWrite(srcRep);
                 uint[] storage srcRepNew = checkpoints[srcRep][nextSrcRepNum]
                     .tokenIds;
                 checkpoints[srcRep][nextSrcRepNum].timestamp = block.timestamp; // faithful: elided checkpoint ts write
+                delete checkpoints[srcRep][nextSrcRepNum].tokenIds; // FIX: rebuild the written checkpoint from scratch
                 // All the same except what owner owns
 ...
-                numCheckpoints[srcRep] = srcRepNum + 1;
+                numCheckpoints[srcRep] = nextSrcRepNum + 1; // FIX: a reused checkpoint is not counted again
             }
 
             if (dstRep != address(0)) {
                 uint32 dstRepNum = numCheckpoints[dstRep];
-                uint[] storage dstRepOld = dstRepNum > 0
+                uint[] memory dstRepOld = dstRepNum > 0 // FIX: snapshot the old list (it may be the slot rewritten below)
                     ? checkpoints[dstRep][dstRepNum - 1].tokenIds
                     : checkpoints[dstRep][0].tokenIds;
                 uint32 nextDstRepNum = _findWhatCheckpointToWrite(dstRep);
                 uint[] storage dstRepNew = checkpoints[dstRep][nextDstRepNum]
                     .tokenIds;
                 checkpoints[dstRep][nextDstRepNum].timestamp = block.timestamp; // faithful: elided checkpoint ts write
+                delete checkpoints[dstRep][nextDstRepNum].tokenIds; // FIX: rebuild the written checkpoint from scratch
 ...
                 for (uint i = 0; i < dstRepOld.length; i++) {
                     uint tId = dstRepOld[i];
-                    dstRepNew.push(tId); // @> VULN: on a same-block move dstRepNew ALIASES dstRepOld (checkpoint reuse), so this pushes onto the array whose .length is re-read each iteration -> unbounded duplication of delegated tokenIds
+                    dstRepNew.push(tId); // fixed: dstRepOld is a memory snapshot and dstRepNew was cleared, so each old id is copied exactly once
                 }
 ...
-                numCheckpoints[dstRep] = dstRepNum + 1;
+                numCheckpoints[dstRep] = nextDstRepNum + 1; // FIX: a reused checkpoint is not counted again
```

**Why it stops the exploit.** The attack's second delegation in the same block resolves to the
checkpoint the first one wrote, so on the original code `dstRepOld` and `dstRepNew` are the same
storage array and the copy loop keeps pushing onto the array whose length bounds it, until the
12M-gas call runs out of gas. With the fix the loop reads a memory snapshot of length 1 and writes
into the cleared checkpoint, so the call succeeds: the delegatee's list is `[1, 2]` (2 votes) in a
single checkpoint. `run()`'s own `require(secondMoveReverted, ...)` then reverts with
`second same-block delegation did NOT revert (no DoS)`, the whole run is rolled back and nothing is
recorded at the harm probe. The same rebuild also removes the other two effects the finding lists:
a same-block move now takes the owner's ids out of the source's latest checkpoint, and the
checkpoint count no longer grows past the checkpoints actually written.

**Provenance.** Pashov's recommendation is to adjust `_moveAllDelegates` and `_moveTokenDelegates`
to account for moves performed in the same block; it gives no code. The report names a fixes
commit in `Kittenswap/contracts`, but that repository is not public, so the shipped change could
not be checked. Velodrome v1, the fork parent, has the same code, and Velodrome v2 replaced
token-list delegation, so there is no public upstream fix to adopt. The patch implements the
recommendation in the smallest way that makes a reused checkpoint correct: snapshot, clear,
rebuild, and count only written checkpoints.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa.sol](patch/src/test/58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa.sol);
[test/58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa_patch.sol](test/58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sameBlockRedelegation_bricksDelegation` (control, original code) | PASS: 1 vote after the first delegation, the second same-block delegation reverts (out of gas), still 1 vote |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `second same-block delegation did NOT revert (no DoS)`, nothing at the harm probe; the attack's two calls made directly both succeed: 2 votes, 1 checkpoint |
| `test_patched_sameBlockRedelegationKeepsListsExact` (functionality) | PASS: two delegations and a re-delegation in one block leave the source with 1 vote and the target with 1, one checkpoint each; a move in a later block opens a second checkpoint on both sides (0 and 2 votes) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed escrow. "Go to the fix" stops in the second delegation on the line
that clears the reused checkpoint before it is rebuilt.
