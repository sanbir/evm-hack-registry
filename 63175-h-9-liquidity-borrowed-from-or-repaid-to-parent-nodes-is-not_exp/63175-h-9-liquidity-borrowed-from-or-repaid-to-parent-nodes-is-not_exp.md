# Ammplify — H-9: Parent borrow marks sibling but settle skips sibling mint

> **Vulnerability classes:** decimal-mismatch · fee-theft · price-manipulation

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/sherlock` · `fee-theft` · `data-corruption/price-manipulation`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — pool vs node accounting diverge; enables draining protocol balances |
| **Protocol** | Ammplify |
| **Vulnerable code** | `solveLiq` sets `sibling.preBorrow` but settle route omits sibling |
| **Finding** | #63175 / issue 424 · anonymousjoe, blockace, panprog |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Taker demand on a child forces borrow from parent.
2. Sibling also receives `preBorrow` (parent liq = both children).
3. Settle walks only the op route (child+parent), **not** sibling.
4. Uniswap never mints sibling liq → accounting lies; price games steal funds.

---

## The vulnerable code

```solidity
sibling.preBorrow += borrow; // @> VULN: sibling not on settle route
sibling.dirty = true;
// FIX: second settle pass over siblings / include both children in route
```

## Diagrams

```mermaid
flowchart TD
    A["Borrow from parent for right child"] --> B["sibling.left preBorrow += amt"]
    B --> C["settle route = right + parent only"]
    C --> D["left never minted in pool"]
    D --> E["Accounting broken / drain path"]
```

## Fix

**Settle the sibling that receives liquidity borrowed from the parent.** When `_solveLiq`
borrows from the parent it now also sets a `sibDirty` flag on the borrowing node, and
`settleRouteRight` visits the flagged sibling: `_settleSibling` moves the sibling's `preBorrow`
into `borrowed` and settles it, so its share of the borrow is minted in the pool. The only
layout change is one `bool` appended to the end of `LiqNode`; no function is removed or renamed.
This is the pattern Ammplify shipped for this finding
([PR #44, merge commit 6b536bc](https://github.com/itos-finance/AmmplifyPublic/commit/6b536bc962853301279085fd46bf0b3975d0c406)).

```diff
     bool dirty;
+    bool sibDirty; // FIX: set when this node borrows from its parent: its sibling must be settled too
 }
@@
         node.borrowed += borrow;
         node.dirty = true;
-        // FIX: also ensure sibling is on settle route / mint sibling Uniswap liq
-        sibling.preBorrow += borrow; // @> VULN: sibling preBorrow set but sibling not on settle route — Uniswap liq never minted for sibling
+        node.sibDirty = true; // FIX: tells the settle walk to visit our sibling
+        sibling.preBorrow += borrow; // settled by _settleSibling on the settle walk
         sibling.dirty = true;
     }
 
-    /// @dev Settle only the route for right-node op: R and P (NOT sibling L).
+    /// @dev Settle the route for right-node op: R and P, plus sibling L when R borrowed from P.
     function settleRouteRight() external {
         _settleNode(KEY_R);
+        _settleSibling(KEY_R, KEY_L); // FIX: also visit the sibling that solveLiq dirtied
         _settleNode(KEY_P);
-        // KEY_L never visited — preBorrow not applied to pool
     }
@@
+    /// @dev FIX: settle a sibling that is off the route but received preBorrow from the parent.
+    /// Apply its preBorrow to borrowed (the protocol's LiqWalkerLite.solveSibLiq), then mint/burn its pool liq.
+    function _settleSibling(bytes32 nodeKey, bytes32 sibKey) internal {
+        LiqNode storage node = nodes[nodeKey];
+        if (!node.sibDirty) return;
+        node.sibDirty = false;
+        LiqNode storage sib = nodes[sibKey];
+        sib.borrowed += sib.preBorrow;
+        sib.preBorrow = 0;
+        _settleNode(sibKey);
+    }
```

**Why it stops the exploit.** The attack relies on the left node [480,720] being credited
50e18 of `preBorrow` from the parent while the settle walk (right node, then parent) never
visits it, so its pool liquidity stays 0. With the fix, the right node's borrow sets `sibDirty`,
the second `settleRouteRight()` calls `_settleSibling`, the left node's `borrowed` becomes 50e18
and 50e18 is minted for its range: pool liquidity equals node accounting (50e18 = 50e18). The
PoC's `require(siblingPoolLiq == 0, "sibling never minted in pool")` therefore fails and the
whole `run()` reverts.

**Provenance.** Ammplify fixed Sherlock issue 424 in PR #44 (branch `424-BorrowSiblingLiq`;
the change is commit [65bdcef](https://github.com/itos-finance/AmmplifyPublic/commit/65bdcef45118b8162b8a7d183bbf004fbd5148f7)):
`solveLiq` marks the borrowing or repaying node with `setDirtyWithSib()`, and the `PoolWalker`
then visits that node's sibling, applies its `preBorrow` with `LiqWalkerLite.solveSibLiq` and
updates its pool liquidity. The audit's suggested mitigation (a second settlement pass over a
route that includes all siblings) is the same idea. The patch applies that pattern to this
reduction: a `sibDirty` bool instead of the protocol's `uint8` dirty bit field, and only the
borrow branch, because the reduction has no repay branch. The PR's other changes (taking on
the way down and making on the way up, dust payments, compound fee tracking) are not part of
this bug and are left out. The reduction also does not apply the parent's `preLend` to its
`lent` (the protocol does that when the liquidity walk solves the parent); that simplification
is outside this finding and unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not.sol](patch/src/test/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not.sol);
[test/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not_patch.sol](test/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_siblingNotSettled` (control, original code) | PASS: sibling `preBorrow` 50e18, sibling pool liquidity 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `sibling never minted in pool`; replaying its calls, the sibling's pool liquidity is 50e18 = its net liquidity, `preBorrow` 0 |
| `test_patched_settleWithoutBorrowUnchanged` (no borrow) | PASS: right 200e18, parent 100e18, sibling untouched at 0 |
| `test_patched_siblingSettledOnce` (borrow, settle twice) | PASS: sibling minted 30e18 once, no double mint on the second settle |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops where `_settleSibling` applies the
sibling's `preBorrow` on the second settle walk.

## Sources

- [AuditVault #63175](https://github.com/Auditware/AuditVault/blob/main/findings/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not.md)
- [Sherlock #424](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/424)
- Source: `src/walkers/Liq.sol` solveLiq
