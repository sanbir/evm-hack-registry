# f(x) Protocol: An attacker uses dust redeems (no minimum rawDebt) to append 800+ child nodes to a tick's 

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61788-attacker-can-lock-user-funds-through-redeem-function-openzep.md -->

## Root cause

An attacker uses dust redeems (no minimum rawDebt) to append 800+ child nodes to a tick's parent-pointer chain; the verbatim recursive TickLogic._getRootNodeAndCompress then exhausts the 30M block gas limit whenever a victim calls operate() to close/update a position in that tick, permanently locking the victim's 100e18 collateral (position becomes un-closable), while the PR #22 iterative fix reso

```solidity
            uint256 debtRatioCompressed;
            (root, collRatioCompressed, debtRatioCompressed) = _getRootNodeAndCompress(parent); // @> unbounded recursion: reverts (stack overflow / OOG) on attacker-lengthened chains
            collRatio = (collRatio * collRatioCompressed) >> 60;
            debtRatio = (debtRatio * debtRatioCompressed) >> 60;
            metadata = metadata.insertUint(root, PARENT_OFFSET, 48);
            metadata = metadata.insertUint(collRatio, COLL_RATIO_OFFSET, 64);
```

## Why it's exploitable here

An attacker uses dust redeems (no minimum rawDebt) to append 800+ child nodes to a tick's parent-pointer chain; the verbatim recursive TickLogic._getRootNodeAndCompress then exhausts the 30M block gas limit whenever a victim calls operate() to close/update a position in that tick, permanently locking the victim's 100e18 collateral (position becomes un-closable), while the PR #22 iterative fix resolves the identical chain in <1.2M gas.

## Attack path

```mermaid
flowchart TD
  S0["Write bitfield into packed word"]
  S1["Read bitfield from packed word"]
  S2["Token decimals constant"]
  S3["Token totalSupply storage"]
  S4["Store position under a tick node"]
  H["An attacker uses dust redeems (no minimum rawDebt) to append 800+ chil"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L53** — Write bitfield into packed word: Setup: assembly helper that clears a slot and ORs a value into a packed storage word — bit-packing plumbing for the tick tree.
2. **L59** — Read bitfield from packed word: Setup: assembly helper that shifts and masks a sub-field out of a packed word — the read side of the tick-tree bit packing.
3. **L69** — Token decimals constant: Setup: declares the mock token's 18 decimals — test scaffolding, unrelated to the tick-chain gas bug.
4. **L70** — Token totalSupply storage: Setup: the mock token's `totalSupply` slot, part of the harness rather than the vulnerable traversal path.
5. **L141** — Store position under a tick node: Setup: records the victim's position (collateral and debt) pointing at tick `nodeId`, whose parent chain the attacker will later bloat.
6. **L148** — Load tick node metadata: Reads the tick node's packed metadata as `_getRootNodeAndCompress` starts walking the parent-pointer chain toward the root.
7. **L159** — Compound debt ratio per chain node: Root-cause: recursive `_getRootNodeAndCompress` compounds `debtRatio` once per parent node, so a dust-grown 800+ node chain exhausts the 30M block gas limit.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 61788-attacker-can-lock-user-funds-through-redeem-function-openzep_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An attacker uses dust redeems (no minimum rawDebt) to append 800+ child nodes to a tick's parent-pointer chain; the verbatim recursive TickL**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Walk the tick parent chain iteratively instead of recursing.** `_getRootNodeAndCompress` now follows parent pointers in a loop and compresses the path with transient storage. Storage layout and the `operate()` interface are unchanged. This is the fix f(x) Protocol shipped ([PR #22](https://github.com/AladdinDAO/fx-protocol-contracts/pull/22)).

```diff
-    /// @dev VERBATIM vulnerable recursive root finder (TickLogic.sol L65-85).
+    /// @dev VERBATIM iterative root finder (PR #22 fix).
     function _getRootNodeAndCompress(uint256 node) internal returns (uint256 root, uint256 collRatio, uint256 debtRatio) {
-        // @note We can change it to non-recursive version to avoid stack overflow. Normally, the depth should be `log(n)`,
-        // where `n` is the total number of tree nodes. So we don't need to worry much about this.
-        bytes32 metadata = tickTreeData[node].metadata;
-        uint256 parent = metadata.decodeUint(PARENT_OFFSET, 48);
+        // @note On average, the expected length of the chain should be `log(n)`, where `n` is the total number of tree nodes.
+        // So we don't need to worry much about the gas usage.
+        // In normal cases, the length is bounded by `max(min(adjacent tick gap))`. And in worse case, someone try to create
+        // a long chain of nodes. We have `ErrorTickNotMoved` check in `_liquidateTick`, the maximum length of the chain is `65536`.
+        // And if someone did create a long chain, we have a public admin function to compress the chain manually and externally.
+        uint256 depth;
+        bytes32 metadata;
+        root = node;
+        while (true) {
+            // @dev no need to clean the transient storage, it will be overwritten.
+            assembly {
+                tstore(depth, root)
+                depth := add(depth, 1)
+            }
+            metadata = tickTreeData[root].metadata;
+            uint256 parent = metadata.decodeUint(PARENT_OFFSET, 48);
+            if (parent == 0) break;
+            root = parent;
+        }
+        // depth - 1
+        metadata = tickTreeData[root].metadata;
         collRatio = metadata.decodeUint(COLL_RATIO_OFFSET, 64);
         debtRatio = metadata.decodeUint(DEBT_RATIO_OFFSET, 64);
-        if (parent == 0) {
-            root = node;
-        } else {
-            uint256 collRatioCompressed;
-            uint256 debtRatioCompressed;
-            (root, collRatioCompressed, debtRatioCompressed) = _getRootNodeAndCompress(parent); // @> unbounded recursion: reverts (stack overflow / OOG) on attacker-lengthened chains
-            collRatio = (collRatio * collRatioCompressed) >> 60;
-            debtRatio = (debtRatio * debtRatioCompressed) >> 60;
-            metadata = metadata.insertUint(root, PARENT_OFFSET, 48);
-            metadata = metadata.insertUint(collRatio, COLL_RATIO_OFFSET, 64);
-            metadata = metadata.insertUint(debtRatio, DEBT_RATIO_OFFSET, 64);
-            tickTreeData[node].metadata = metadata;
+        if (depth > 1) {
+            for (uint256 i = depth - 2; ; --i) {
+                assembly {
+                    node := tload(i)
+                }
+                metadata = tickTreeData[node].metadata;
+                collRatio = (collRatio * metadata.decodeUint(COLL_RATIO_OFFSET, 64)) >> 60;
+                debtRatio = (debtRatio * metadata.decodeUint(DEBT_RATIO_OFFSET, 64)) >> 60;
+                metadata = metadata.insertUint(root, PARENT_OFFSET, 48);
+                metadata = metadata.insertUint(collRatio, COLL_RATIO_OFFSET, 64);
+                metadata = metadata.insertUint(debtRatio, DEBT_RATIO_OFFSET, 64);
+                tickTreeData[node].metadata = metadata;
+                if (i == 0) break;
+            }
         }
     }
```

**Why it stops the exploit.** The victim's `operate()` still has to resolve a depth-800 parent chain. The recursive finder cannot finish that walk inside 30M gas, so the close reverts and 100e18 collateral stays locked. The iterative finder returns root 800 in 5,137,515 gas, `operate()` writes `nodeId = 800` and leaves collateral at 100e18, and the exploit's `require(buggyOperateReverted)` reverts with `expected buggy operate() to revert (funds locked)`. The sink never receives the 100e18 lock marker.

**Provenance.** OpenZeppelin recommended a non-recursive `_getRootNodeAndCompress` and a minimum `rawDebt` check. The team shipped both in PR #22, plus a tick-movement check on redeem and an admin compress function. This PoC seeds the parent-pointer chain directly and has no `redeem` path, so the patch applies only the iterative root finder — the same body already present as `FxPoolFixed`. The write-up's claim that the iterative finder finishes in under 1.2M gas does not match this Foundry run: patched `operate()` on the depth-800 chain used 5,137,515 gas, still well under the 30M budget.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61788-attacker-can-lock-user-funds-through-redeem-function-openzep.sol](patch/src/test/61788-attacker-can-lock-user-funds-through-redeem-function-openzep.sol); [test/61788-attacker-can-lock-user-funds-through-redeem-function-openzep_patch.sol](test/61788-attacker-can-lock-user-funds-through-redeem-function-openzep_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deepChainLocksPositionViaRecursiveRootFinder` (control, original code) | PASS: depth-800 `operate()` reverts under 30M gas; sink marker records 100e18 locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expected buggy operate() to revert (funds locked)`; sink marker stays 0 |
| `test_patched_operateResolvesDeepAndShallowChains` (functionality) | PASS: depth 20 and depth 800 both resolve; collateral stays 100e18; deep `operate()` uses 5,137,515 gas |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the iterative `while` loop that walks the parent chain.
