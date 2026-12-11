# Hinkal: Tree capacity guard uses `!=` instead of `<=`, letting an overflow overwrite an earlier commitment

> **Vulnerability classes:** vuln/off-by-one · vuln/state-corruption · vuln/merkle-tree
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60150-commitments-can-be-overwritten-by-overflowing-the-tree-quant.md -->

## Root cause

The full-tree guard checks `require(newIndex != 2**LEVELS)` (line 59) instead of `<=`, so once the tree is full an insert with newIndex > 2**LEVELS passes. The overflowing leaf is then written at an index that aliases an earlier position, and its parent (index/2) wraps back into the leaf region (onto MINIMUM_INDEX) — overwriting a previously-stored commitment and invalidating that depositor's funds.

```solidity
    // VERBATIM buggy capacity guard from the finding: uses `!=` instead of `<`.
    function insert(bytes32 leaf) public {
        uint256 newIndex = m_index;
        require(newIndex != uint256(2) ** LEVELS, "Tree is full."); // @>
        _insert(leaf);
```

## Why it's exploitable here

- `require(newIndex != 2**LEVELS)` passes for any `newIndex > 2**LEVELS`, so the tree is not actually capacity-bounded.
- The overflowing leaf's parent (`index/2`) aliases `MINIMUM_INDEX`, so a previously-stored commitment slot is overwritten.
- The overwritten commitment is silently invalidated — that depositor's funds become unspendable.

## Attack path

```mermaid
flowchart TD
  A["Tree filled to its 16-leaf capacity"] --> B["Extra insert: newIndex > 2**LEVELS"]
  B --> C["Guard require(newIndex != 2**LEVELS) still passes"]
  C --> D["Overflow leaf aliases an earlier slot"]
  D --> E["Parent index wraps onto MINIMUM_INDEX"]
  E --> F["Earlier commitment overwritten / invalidated"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `MerkleBase`:

1. **Line 60** — the `!=` guard (line 59) lets `_insert` run even though the tree is already full.
2. **Line 43** — **VULN.** nodes[newIndex] is set for the overflowing index, which aliases (overwrites) an earlier commitment's slot.
3. **Line 47** — the parent index (index/2) lands on MINIMUM_INDEX, corrupting a previously-stored commitment.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua_exp
forge test -vv
```

Expected: both tests PASS — the exploit test overflows the tree and asserts the first depositor's commitment slot was overwritten; the fixed `<=` guard reverts the overflowing insert. The browser EVM Playground is served at `/hacks/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua/`.

## Remediation

Use `require(newIndex <= 2**LEVELS, "Tree is full")` so the tree can never be overflowed.

## Fix

**Cap the leaf count at 2^LEVELS in both insert() and insertMany().** `insert()` now requires
the leaf count after the insert to be at most `2**LEVELS` instead of `newIndex != 2**LEVELS`, and
`insertMany()`, which had no check at all, rejects a batch that does not fit before inserting
anything. These are the checks Hinkal shipped in its `Merkle.sol`
([published source](https://github.com/Hinkal-Protocol/Hinkal-Contracts-Circuits/blob/e3a8f672caff1621aaf46f2a35864c9ad6bd7789/contracts/Merkle.sol)).
Storage layout and the external interface are unchanged; `_insert()` and `MerkleBaseFixed` are untouched.

```diff
-    // VERBATIM buggy capacity guard from the finding: uses `!=` instead of `<`.
+    // FIX: the leaf count after this insert may not exceed 2^LEVELS (admits the last leaf).
     function insert(bytes32 leaf) public {
         uint256 newIndex = m_index;
-        require(newIndex != uint256(2) ** LEVELS, "Tree is full."); // @>
+        require(newIndex + 1 <= uint256(2) ** LEVELS, "Tree is full.");
         _insert(leaf);
     }
 
-    // Unguarded: loops the raw insertion routine with NO capacity check, so it can
-    // push m_index past 2^LEVELS and overwrite previously stored commitments.
+    // FIX: the whole batch must fit, so m_index can never pass 2^LEVELS.
     function insertMany(bytes32[] calldata leaves) external {
+        require(m_index + leaves.length <= uint256(2) ** LEVELS, "Tree is full.");
         for (uint256 i = 0; i < leaves.length; i++) {
             _insert(leaves[i]);
         }
```

**Why it stops the exploit.** The PoC overflows the tree through `insertMany()`: after the legal
16-leaf fill (`m_index` = 32) it pushes 4 more leaves, and the first of them, at index 32,
overwrites its parent, slot 16, which holds the first depositor's commitment. With the fix, the
fill still passes (16 + 16 = 32 <= 32), but the overflow batch fails the check (32 + 4 = 36 > 32)
and reverts with `Tree is full.` before any leaf is written. The revert unwinds the whole `run()`:
the first commitment is never overwritten and the probe receives nothing (0 instead of 1e18). A
single `insert()` on a full tree is rejected too, and every slot from 16 to 31 can still be filled.

**Provenance.** Quantstamp recommended `<=` in `insert()` plus a capacity check in
`insertMany()`. Hinkal marked the issue fixed ("Required checks in Merkle were added", commits
`d3a45d4` and `b93443b`, which are not public); its published `Merkle.sol` advances `m_index`
first and then checks `require(m_index <= uint256(2) ** LEVELS, "Tree is full.")` in both
functions. This PoC's `MerkleBase` keeps `m_index` at the next free slot rather than past it, so
the same bound is written as `newIndex + 1 <= 2**LEVELS` and `m_index + leaves.length <= 2**LEVELS`.
A literal `newIndex <= 2**LEVELS`, as the Remediation above says, would still accept one leaf at
index 32 in this indexing. In this reproduction the original `insert()` check already rejects
index 32, so the reachable overflow is the unguarded `insertMany()`, the second half of the fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua.sol](patch/src/test/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua.sol);
[test/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua_patch.sol](test/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_overflow_overwrites_first_commitment` (control, original code) | PASS: `m_index` reaches 36, slot 16 no longer holds the first commitment, 1e18 marked as invalidated |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Tree is full.`; nothing overwritten, 0 sent to the probe |
| `test_patched_overflowBatchRejectedFirstCommitmentKept` (fix) | PASS: 16-leaf fill succeeds, the 4-leaf batch and a single `insert()` revert, `m_index` stays 32, slot 16 keeps the first commitment |
| `test_patched_fillToCapacityStillWorks` (functionality) | PASS: 15 leaves via `insertMany()` plus the final leaf via `insert()`; all 16 leaves and every internal node match a recomputed tree |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed tree. "Go to the fix" stops on the `insertMany()` capacity check that
rejects the overflow batch.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/60150-commitments-can-be-overwritten-by-overflowing-the-tree-quant.md
