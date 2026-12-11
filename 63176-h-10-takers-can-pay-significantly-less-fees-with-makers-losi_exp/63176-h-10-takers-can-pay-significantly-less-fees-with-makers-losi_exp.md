# Ammplify — H-10: `subtreeBorrowedX/Y` is node-only (makers underpaid)

> **Vulnerability classes:** fee-calculation · fee-theft

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/sherlock` · `fee-calculation` · `fee-theft`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — makers lose up to ~99% of taker fees when parent touched first |
| **Protocol** | Ammplify |
| **Vulnerable code** | Fee base uses `node.subtreeBorrowedX` without rolling up children |
| **Finding** | #63176 / issue 426 · panprog (+ others) |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Child holds large `subtreeBorrowed`; parent holds small own borrow.
2. Fee charge on parent adds only `parent.subtreeBorrowedX` (node-only).
3. Child mass ignored → fees ~418 vs correct ~20979 in the demo numbers.
4. Takers underpay; makers lose the residual.

---

## The vulnerable code

```solidity
totalXBorrows += node.liq.subtreeBorrowedX; // @> VULN: not a true subtree sum
// FIX: ownBorrow + children.subtreeBorrow like subtreeTLiq
```

## Diagrams

```mermaid
flowchart TD
    A["Parent own borrow 418"] --> C["Charge at parent"]
    B["Child borrow 20561"] -.->|not rolled up| C
    C --> D["Fee base = 418 only"]
    D --> E["Makers underpaid ~98 percent"]
```

## Fix

**Roll each node's subtree borrow up from its own borrow and its children's subtree borrows.**
`addTakerBorrow` now books a taker borrow only on the node's own `ownBorrowedX/Y`, then recomputes
`subtreeBorrowedX/Y` bottom-up: the leaf's subtree borrow is its own borrow, the parent's is its
own borrow plus the child's subtree borrow, the same way `subtreeTLiq` is maintained. The fee
charge in `chargeFeesOnParent` is unchanged (only its comments); no storage or interface change.
This is the fix Ammplify shipped
([AmmplifyPublic commit 69d545a](https://github.com/itos-finance/AmmplifyPublic/commit/69d545a5bc9c0cdae25e4299b3b765b7195abaa2)).

```diff
-    /// @dev Record taker borrow on a node (only updates that node's subtreeBorrowed).
+    /// @dev Record taker borrow on a node's own borrow, then roll the subtree sums up.
     function addTakerBorrow(bool onParent, uint256 xBorrow, uint256 yBorrow, uint256 tLiq) external {
         if (onParent) {
             parent.tLiq += tLiq;
-            // Source: Liq.sol — only node's own borrow
-            parent.subtreeBorrowedX += xBorrow;
-            parent.subtreeBorrowedY += yBorrow;
             parent.ownBorrowedX += xBorrow;
             parent.ownBorrowedY += yBorrow;
         } else {
             child.tLiq += tLiq;
-            child.subtreeBorrowedX += xBorrow;
-            child.subtreeBorrowedY += yBorrow;
             child.ownBorrowedX += xBorrow;
             child.ownBorrowedY += yBorrow;
         }
+        // FIX: walk up like subtreeTLiq: leaf = own borrow, parent = own + children's subtree
+        child.subtreeBorrowedX = child.ownBorrowedX;
+        child.subtreeBorrowedY = child.ownBorrowedY;
+        parent.subtreeBorrowedX = parent.ownBorrowedX + child.subtreeBorrowedX;
+        parent.subtreeBorrowedY = parent.ownBorrowedY + child.subtreeBorrowedY;
     }
```

**Why it stops the exploit.** The harm is the short fee base: charging at the parent read
`parent.subtreeBorrowedX`, which held only the parent's own 418e18 borrow and none of the child's
20561e18, so at a 100% rate takers paid 418e18 instead of 20979e18. With the fix the child's
borrow is rolled into the parent, `chargeFeesOnParent` bills 20979e18, the same as
`correctChargeOnParent`, and nothing is underpaid. The run's check that it got the short charge
(`require(buggyPaid == 418e18, "buggy charges only parent own")`) reverts and the run is rolled back.

**Provenance.** The Sherlock finding (issue 426) recommends tracking each node's own borrow and
updating `subtreeBorrowX/Y` from it and the children's `subtreeBorrow`, like `subtreeMLiq` and
`subtreeTLiq`. Ammplify did that in commit 69d545a ("Switching to tracking borrows exactly"):
`LiqNode` gains `borrowedX/Y`, the taker branch of `modify` writes `borrowedX/Y` instead of
`subtreeBorrowedX/Y`, and the walker's up step sets
`subtreeBorrowedX = lNode.subtreeBorrowedX + rNode.subtreeBorrowedX + borrowedX` (a leaf takes its
own `borrowedX`). The same commit also reworks how collected fees are split among takers; only the
roll-up is adopted here. The PoC's tree already has `ownBorrowedX/Y` (the model's `borrowedX/Y`)
and a single child under the parent, so the roll-up is own borrow plus that child's subtree
borrow. The Sherlock judging thread did not load (404), so the commit is matched to the finding by
what it changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi.sol](patch/src/test/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi.sol);
[test/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi_patch.sol](test/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_parentChargeIgnoresChildBorrow` (control, original code) | PASS: parent charge 418e18, correct charge 20979e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy charges only parent own`; the same borrows are then charged 20979e18 at the parent, equal to the correct charge |
| `test_patched_subtreeBorrowsRollUp` (functionality) | PASS: a parent-only borrow is charged once (418e18); booking child then parent gives subtree sums 20979e18 / 10e18; a 50% rate charges half |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed tree. "Go to the fix" stops on the roll-up that adds the child's
20561e18 borrow to the parent's subtree borrow.

## Sources

- [AuditVault #63176](https://github.com/Auditware/AuditVault/blob/main/findings/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi.md)
- [Sherlock #426](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/426)
- Source: `src/walkers/Liq.sol` / Fee walker borrow base
