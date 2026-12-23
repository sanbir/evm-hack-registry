# Hinkal: Merkle insert never stores the top root once the tree is half-full, locking every deposit

> **Vulnerability classes:** vuln/state-update-omission · vuln/permanent-fund-lock · vuln/merkle-tree
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-popul.md -->

## Root cause

The insert loop rebuilds the path into the local `prevHash` but only writes lower nodes to storage; at the top level the `if (i != twoPower)` guard skips the final write, so the computed root is never stored to tree[twoPower]. Once the tree is more than half populated the published root stays 0, no membership proof matches, every commitment becomes un-nullifiable, and all deposits are permanently locked.

```solidity
                tree[i] = prevHash; // Left side - value stored
                if (i != twoPower) prevHash = hash(prevHash, 0);
            } else {
                prevHash = hash(tree[i], prevHash); // Right side - value cached // @> top root only cached, NEVER written to tree[twoPower]
            }
```

## Why it's exploitable here

- The root is computed only into a local (`prevHash`) and, at the top level, the `if (i != twoPower)` guard skips the final storage write.
- A zero published root means no valid membership/nullifier proof can ever be produced.
- Every depositor is affected at once — this is a protocol-wide, permanent lock, not a per-user edge case.

## Attack path

```mermaid
flowchart TD
  A["Deposits fill the tree past halfway"] --> B["insertOne rebuilds the path into prevHash"]
  B --> C["if (i != twoPower) skips the root write"]
  C --> D["tree[twoPower] (published root) stays 0"]
  D --> E["No membership proof matches → commitments un-nullifiable"]
  E --> F["All deposited funds permanently locked"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `MiniMerkleBuggy`:

1. **Line 52** — the loop rebuilds the path from the new leaf up toward the root.
2. **Line 53** — the node index is even, so the left-side path is rebuilt.
3. **Line 55** — **VULN.** `if (i != twoPower)` skips the final write for the top level, so the computed root in prevHash is never written to tree[twoPower]; past halfway the stored root stays 0 → commitments un-nullifiable → funds locked.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop_exp
forge test -vv
```

Expected: both tests PASS — the exploit test asserts the published root is 0 past halfway and 10 ETH is recorded locked; the fixed control stores the root so proofs still match. The browser EVM Playground is served at `/hacks/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop/`.

## Remediation

Persist the computed top root to storage on every insert (write it to `tree[twoPower]`), not only the lower nodes.

## Fix

**Store the root computed at the top level once the tree is past halfway.** When an insert reaches
the top level of the loop (`i == twoPower`) on the right-hand branch, the hash it has just computed
is the root of the whole tree. `insertOne` now writes it to `tree[twoPower + 1]` (`tree[4]`, the
level the PoC publishes) instead of keeping it only in the local `prevHash`. One line is added and
the `@>` marker comment on line 57 is dropped (the line-39 comment that said the root is dropped
is updated too); storage layout, interface and the `MiniMerkleFixed`
control contract are unchanged. The `Exploit` makes the same deposits; its `run()` now mints the
LOCKED-DEPOSIT marker only when `allFundsLocked` is true, because the original mints `totalLocked`
whether or not anything is locked. This adapts the fix Hinkal shipped
([published Merkle.sol](https://github.com/Hinkal-Protocol/Hinkal-Contracts-Circuits/blob/e3a8f672caff1621aaf46f2a35864c9ad6bd7789/contracts/Merkle.sol#L77-L91))
to the PoC's reduced tree (see Provenance).

```diff
         for (uint256 i = 0; i <= twoPower; i++) {
             if (currentNodeIndex % 2 == 0) {
                 tree[i] = prevHash; // Left side - value stored
                 if (i != twoPower) prevHash = hash(prevHash, 0);
             } else {
-                prevHash = hash(tree[i], prevHash); // Right side - value cached // @> top root only cached, NEVER written to tree[twoPower]
+                prevHash = hash(tree[i], prevHash); // Right side - value cached
+                if (i == twoPower) tree[i + 1] = prevHash; // FIX: past halfway this is the root - store it
             }
             currentNodeIndex /= 2;
         }
```

```diff
-        marker.mint(SINK, totalLocked);
+        marker.mint(SINK, allFundsLocked ? totalLocked : 0);
```

**Why it stops the exploit.** From the ninth deposit on, the node index at level 3 is 1, so the
top iteration takes the right-hand branch and `prevHash = hash(tree[3], prevHash)` is the root of
the 16-leaf tree. On the original code the loop then ends and that root is lost, leaving `tree[4]`
at 0. With the fix it is written to `tree[4]` on the ninth and again on the tenth insert. After the
same 10 deposits the published root is
`105606353894817482974964047798322499413868105280563890738679685209086386730293`, equal to an
independent rebuild of the tree, `allFundsLocked` is false, and all 10 commitments have valid
membership proofs against it, so none of the 10 ETH is locked and the LOCKED-DEPOSIT marker is 0. Up to half full nothing changes:
the root is `tree[3]` and `tree[4]` is not touched.

**Provenance.** Quantstamp recommended updating `insertOne()` and `insertTwo()` so that
`tree[twoPower]` gets the correct value once the tree is more than half full. Hinkal marked the
finding Fixed in commit `cea4d112` ("Updated insert methods to have root update when tree is at
least half full"). That commit is not public, but Hinkal's published `Merkle.sol` shows the shipped
change in both `insertOne` and `insertTwo`: the store branch runs for
`currentNodeIndex % 2 == 0 || currentNodeIndex == 1`, so the root node (heap index 1) is written to
storage instead of being cached as a right child. Hinkal numbers nodes heap-style (leaves start at
`2^(LEVELS-1)`) and its loop visits the root level. The PoC's reduction numbers leaves from 0 and its
loop (fixed `TWO_POWER = 3`) stops one level below the root, where the top right-hand hash is
already the root. Copied literally, `|| currentNodeIndex == 1` would overwrite `tree[3]` (the left
half's root) with the right half's partial hash and still leave `tree[4]` at 0. The patch therefore
implements the shipped fix's intent in the reduction's terms: store the computed root one level up,
in `tree[twoPower + 1]`. The Remediation above ("write it to `tree[twoPower]`") describes Hinkal's
indexing; in this reduction the same root lives at `tree[twoPower + 1]`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop.sol](patch/src/test/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop.sol);
[test/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop_patch.sol](test/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_funds_irredeemable_when_tree_half_full` (control, original code) | PASS: published root `tree[4]` = 0 after 10 deposits, 10 ETH recorded locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: published root = the reference root (and the `MiniMerkleFixed` root), `allFundsLocked` false, all 10 commitments provable, LOCKED-DEPOSIT marker 0 |
| `test_patched_rootTracksEveryInsert` (fill the tree 1 to 16 leaves) | PASS: up to 8 leaves the root is `tree[3]` and `tree[4]` stays 0; from 9 to 16 `tree[4]` equals the reference root after every insert and the first and newest leaves are provable |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `MiniMerkleBuggy`. "Go to the fix" stops on line 58 during the ninth
deposit, where the root is written to `tree[4]`. The patched run ends with the LOCKED-DEPOSIT
marker at 0 instead of 10.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-popul.md
