# Secured.Fi — same-block self-trade pins `getMarketUnitPrice` at par and drains WBTC

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/logic/price-calculation · vuln/oracle/missing-circuit-breaker

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/SecuredFi_exp.sol](test/SecuredFi_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | Incident ~$104K across bots. This PoC: **0.89899004 WBTC** (~$72K) from TokenVault [output.txt](output.txt) |
| **Vulnerable contract** | `LendingMarketController` [`0x35e9D8e0223A75E51a67aa731127C91Ea0779Fe2`](https://etherscan.io/address/0x35e9D8e0223A75E51a67aa731127C91Ea0779Fe2) (impl / `OrderBookLib.getMarketUnitPrice`) |
| **Victim pool** | TokenVault [`0xB74749b2213916b1dA3b869E41c7c57f1db69393`](https://etherscan.io/address/0xB74749b2213916b1dA3b869E41c7c57f1db69393) |
| **Attacker** | MEV searcher `coffeebabe` [`0xc0ffeebabe…0000`](https://etherscan.io/address/0xc0ffeebabe000000000000000000000000000000) |
| **Attack tx** | [`0xcd6159860783d8d481cc4bf4dceddc88acdca6bb08f6445525b2904cfd75b1da`](https://etherscan.io/tx/0xcd6159860783d8d481cc4bf4dceddc88acdca6bb08f6445525b2904cfd75b1da) (block **25,914,192**) |
| **Chain / block / date** | Ethereum / fork **25,914,191** then `vm.roll(25914192)` / 2026-09 |
| **Bug class** | `getMarketUnitPrice` = same-block `blockTotalAmount / blockTotalFutureValue` with no TWAP. Cross-account self-trade at par (10000) makes a cheap lend look fully-backed; `withdraw` takes real WBTC |

---

## TL;DR

Secured.Fi values lending-order-book collateral from `getMarketUnitPrice()`. Within a block that is:

`unitPrice = blockTotalAmount * 10000 / blockTotalFutureValue`

as soon as `isReliableBlock` (volume ≥ `minimumReliableAmount`, or a fresh market). **No time-weighting.** The collateral path reads it `isReadOnly = true`, so it always takes that same-block ratio.

A **cross-account** self-trade (two attacker contracts so LEND and BORROW do not net out) fills enough volume at **par (10000)** to pin the ratio. A cheaply acquired lend (unitPrice=3, huge future value per principal) is then treated as fully-backed collateral. `TokenVault.withdraw` pays **real WBTC**.

Flash-loan 0.91 WBTC from Balancer (fee 0), repay, keep **0.899 WBTC**. Downstream WETH swap / builder bribe omitted (not the bug). Copycat USDC drains omitted.

---

## Background

Fixed-rate order book: `executeOrder(ccy, maturity, side, amount, unitPrice)` with side 0=LEND, 1=BORROW, `unitPrice` in 1e4 (`10000` = par). TokenVault `deposit`/`withdraw` uses the controller's unit price as the collateral haircut.

One-account LEND+BORROW nets to nothing. Two accounts make a real fill.

---

## The vulnerable code

Verified `OrderBookLib` (from PoC comments):

```solidity
function getMarketUnitPrice(self, isReadOnly) {
    unitPrice = blockUnitPriceHistory[0];
    if ((lastOrderTimestamp != block.timestamp || unitPrice == 0 || isReadOnly) && isReliableBlock)
        unitPrice = blockTotalAmount * 10000 / blockTotalFutureValue; // PRICE_DIGIT
}

// updateBlockUnitPriceHistory: SUMS fills in this block;
// isReliableBlock = true once blockTotalAmount >= minimumReliableAmount
```

Collateral reads `isReadOnly = true` → always the manipulated same-block ratio.

---

## Root cause

1. **Same-block volume-weighted price is attacker-controlled** if the attacker is both sides.
2. **`isReliableBlock` is a volume gate**, not a manipulation bound — flash liquidity clears it.
3. **Withdraw trusts that unit price** as if it were a TWAP.

---

## Preconditions

- Open WBTC book (`bytes32("WBTC")`, maturity 1830211200).
- TokenVault holds ~0.91 WBTC.
- Two attacker accounts; Balancer WBTC flash.

PoC `vm.roll`s to 25,914,192 so per-block totals reset (`lastOrderTimestamp != block.timestamp`).

---

## Attack walkthrough

From [test/SecuredFi_exp.sol](test/SecuredFi_exp.sol) `receiveFlashLoan`:

1. Deposit 0.91 WBTC. Post a **unitPrice=3** lend (huge future value) plus dust orders; withdraw against the inflated valuation.
2. Transfer 0.90 WBTC to `SecuredFiMaker`; maker `depositAndLend(0.90, 10000)`; exploit `BORROW` 0.90 at par — real fill pins `getMarketUnitPrice` at 10000. Withdraw 0.90.
3. Dust orders + `_withdraw(max)` empty the vault's remaining WBTC.
4. Repay Balancer 0.91; keep **0.89899004 WBTC**.

```
TokenVault WBTC after: 0.01271959
attacker WBTC profit:  0.89899004
[PASS] testExploit()
```

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor E as Exploit
    participant M as Maker account
    participant C as LendingMarketController
    participant V as TokenVault

    E->>V: deposit 0.91 WBTC flash
    E->>C: cheap lend unitPrice 3
    E->>V: withdraw against inflated FV
    E->>M: 0.90 WBTC
    M->>C: lend 0.90 at par 10000
    E->>C: borrow 0.90 at par
    Note over C: same-block fill pins unit price at par
    E->>V: withdraw real WBTC
    Note over E: net +0.899 WBTC after flash repay
```

```mermaid
flowchart TD
    P["getMarketUnitPrice = this block's amount/FV"]
    S["Cross-account self-trade at par"]
    R["isReliableBlock flips on flash volume"]
    W["withdraw pays real WBTC as if fully backed"]
    P --> S --> R --> W
    style P fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style W fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **TWAP / previous-block price** for collateral, never the in-progress block's fill ratio.
2. **Exclude self-matched volume** (same beneficiary / same tx.origin) from `blockTotalAmount`.
3. **Cap unit-price move per block**; revert withdraw if price jumped more than X bps.
4. Value collateral off deposit principal, not off manipulated future-value.

---

## Fix

**Unlink matched order-book nodes with a red-black delete instead of relinking and rotating.** The patch changes only `dropLeft` and `dropRight` (the order-matching sweep) in `OrderStatisticsTreeLib`, which is inlined into `OrderActionLogic` (`0x41eb…750b`), the library the WBTC market delegatecalls for `executeOrder`, `cancelOrder` and `cleanUpFunds`. Each fully matched node is now removed from the end of the tree with a standard red-black delete, through a new private helper `_unlinkEdgeNode` and the library's existing `removeFixup`. The matched node keeps its order data, so its orders still read as filled. Storage layout, the external interface and every other function stay the same; `dropLeft` gets the mirror-image change.

```diff
-            self.nodes[cursor].right = 0;
-
-            uint256 parent = self.nodes[cursor].parent;
-
-            if (cursor != EMPTY) {
-                while (parent != EMPTY) {
-                    if (parent < cursor) {
-                        // Relink the nodes
-                        if (self.nodes[cursor].parent != parent) {
-                            self.nodes[cursor].parent = parent;
-                            self.nodes[parent].right = cursor;
-                            if (self.nodes[cursor].red && self.nodes[parent].red) {
-                                self.nodes[cursor].red = false;
-                            }
-                        }
-
-                        cursor = parent;
-                    }
-
-                    parent = self.nodes[parent].parent;
-                }
+            // Unlink each fully dropped node with a red-black delete, keeping the tree balanced.
+            cursor = last(self);
+            while (
+                cursor > droppedValue ||
+                (cursor == droppedValue && exceededAmount == 0 && exceededAmountInFV == 0)
+            ) {
+                _unlinkEdgeNode(self, cursor);
+                cursor = last(self);
             }
         }
 
         if (amount > totalNodeAmount) {
             remainingAmount = amount - totalNodeAmount;
         }
+    }
 
-        uint256 firstNode = first(self);
-
-        if (firstNode == droppedValue && self.nodes[firstNode].orderTotalAmount == 0) {
-            // The case that all node is dropped.
-            self.root = EMPTY;
-        } else if (
-            droppedValue < self.root ||
-            (droppedValue == self.root && droppedAmount == totalNodeAmount)
-        ) {
-            // The case that the root node is dropped
-            self.root = cursor;
-            self.nodes[cursor].parent = 0;
+    // Red-black delete of the first or last node (at most one child) that keeps its order data,
+    // so its orders read as filled once it is off the tree.
+    function _unlinkEdgeNode(Tree storage self, uint256 value) private {
+        uint256 probe = self.nodes[value].left != EMPTY
+            ? self.nodes[value].left
+            : self.nodes[value].right;
+        uint256 valueParent = self.nodes[value].parent;
+        self.nodes[probe].parent = valueParent;
+        if (valueParent == EMPTY) {
+            self.root = probe;
+        } else if (value == self.nodes[valueParent].left) {
+            self.nodes[valueParent].left = probe;
+        } else {
+            self.nodes[valueParent].right = probe;
         }
-
-        rotateTreeToRight(self);
+        if (!self.nodes[value].red) {
+            removeFixup(self, probe);
+        }
     }
```

**Why it stops the exploit.** The market decides whether an order is still resting by walking its tree node's parent pointers up to the root (`exists`); a node that has fallen off the tree counts as filled, and `cleanUpFunds` credits its future value. In the attack, the 2-sat BORROW at 9300 fills the 9500 and 9300 lends. The old `dropRight` spliced them out by hanging 9200 under 3 and calling `rotateTreeToRight`, which left one side of the lend tree a black node short. The later `cancelOrder(8)` (the unit-price-2 node) then ran `removeFixup` with an empty sibling, and its rotations cut the subtree holding the unit-price-3 lend (order 3) and order 10 off the tree. Order 3 was settled as filled, worth 333,326,668 sats of future value against 99,998 sats lent. On the patched code both matched nodes are deleted with a proper fixup, the tree stays a valid red-black tree, `cancelOrder(8)` removes only its own node, and `cleanUpFunds` still finds 3 active orders (3, 6 and 10) and credits no future value for order 3. The exploit's bool-typed `cleanUpFunds` call cannot decode the return value 3, so the attack transaction reverts with empty data and TokenVault keeps its 0.91170963 WBTC.

**Provenance.** Secured Finance's own incident report by Quantstamp ([2026-09-Quantstamp-Incident-Technical-Report.pdf](https://github.com/Secured-Finance/contracts/blob/develop/audits/2026-09-Quantstamp-Incident-Technical-Report.pdf)) names a single defect: the red-black tree rebalancing in `OrderStatisticsTreeLib`'s order-matching `dropRight` (a faulty `rotateTreeToRight`) detaches a still-live order, which is then settled as filled. That corrects this write-up's root cause above: the report does not blame `getMarketUnitPrice` or same-block pricing, and on the patched tree the attack already fails at its first `cleanUpFunds`, before the par self-trade. The protocol's fix commit [5bb5128](https://github.com/Secured-Finance/contracts/commit/5bb5128417d9f13456322df734a35f0aa3ee5f71) ("improve red-black tree balance handling in drop operations") rewrites the drop operations with a custom black-height rebalancer and also hardens `remove`, `removeFixup` and `insertFixup`. That is 620 changed lines, too large for a minimal patch, and the report notes it is not deployed on any live branch. This patch is our own smaller change that removes the same cause: each matched node is deleted with the library's own red-black delete (the same steps `remove` takes for a node with at most one child). A scratch harness ran 5,000 random sequences of 80 inserts, cancels and drops against it; the tree stayed a valid red-black tree and every order's active flag matched a model, while the original code fails the same check. The tree is also inlined into `OrderBookLogic` (`0x05e7…21b5`), which uses it only for the Itayose opening auction; this attack never reaches it, so only `OrderActionLogic` is replaced.

**Verified with Foundry.** Patched source: [patch/src/contracts/protocol/libraries/OrderStatisticsTreeLib.sol](patch/src/contracts/protocol/libraries/OrderStatisticsTreeLib.sol) (full diff: [patch/fix.diff](patch/fix.diff)); test: [test/SecuredFi_patch.sol](test/SecuredFi_patch.sol). The test etches the patched `OrderActionLogic` runtime built by the site's patch builder, which recompiles the explorer source to the exact on-chain bytecode.

```bash
_shared/run_poc.sh 2026-09-SecuredFi_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsVaultWbtc` (control, original code) | PASS: TokenVault WBTC 0.91170963 → 0.01271959; the exploit keeps 0.89899004 WBTC |
| `test_vulnerable_restingLendSettledAsFilled` (control, original code) | PASS: after the phase-1 orders order 3 is no longer active and `cleanUpFunds` credits 333,326,668 sats of future value |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the attack reverts with empty data; TokenVault keeps 0.91170963 WBTC, the exploit keeps 0 |
| `test_patched_restingLendStaysActive` (same orders, patched code) | PASS: order 3 stays active, `cleanUpFunds` reports 3 active orders, future value credited 0 |
| `test_patched_orderBookStillMatchesAndSettles` (functionality) | PASS: a BORROW fills a 9500 lend, a cancel removes its node, the third lend still rests; the lender gets 1,052,632 future value (1,000,000 × 10,000 / 9,500) |
| `test_patched_lendSweepsBorrowOrders` (functionality) | PASS: a LEND sweeps borrow orders through `dropLeft` (one fully, one partially), the rest still rest and cancel; both sides' future values (819,339 / −830,281) equal the original code's for the same flow |

`testExploit` (the original PoC) still passes on the unpatched fork.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** jumps to the patched `dropRight` loop where the BORROW at 9300 deletes the matched 9500 and 9300 nodes one by one.

## How to reproduce

```bash
_shared/run_poc.sh 2026-09-SecuredFi_exp --mt testExploit -vvvvv
```

Expected: `[PASS] testExploit()` with attacker WBTC profit ≈ 0.899.

---

*Reference: https://x.com/DefimonAlerts/status/2096855557575458950*
