# Secured Finance Exploit — A Broken Order Tree Treats Open Orders as Filled and Pays 0.9 WBTC That Nobody Lent

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/incorrect-accounting · vuln/logic/state-update

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/SecuredFi_exp.sol](test/SecuredFi_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | Incident ~$104K across bots. This PoC: **0.89899004 WBTC** (~$72K) from TokenVault [output.txt](output.txt) |
| **Vulnerable contract** | `OrderStatisticsTreeLib` (`dropRight()` / `dropLeft()` with `rotateTreeToRight()` / `rotateTreeToLeft()`), compiled into `OrderActionLogic` [`0x41eb72013fD9B65fB9b9bBfA36894ca3a630750B`](https://etherscan.io/address/0x41eb72013fD9B65fB9b9bBfA36894ca3a630750B). Users reach it through `LendingMarketController` [`0x35e9D8e0223A75E51a67aa731127C91Ea0779Fe2`](https://etherscan.io/address/0x35e9D8e0223A75E51a67aa731127C91Ea0779Fe2) |
| **Victim pool** | TokenVault [`0xB74749b2213916b1dA3b869E41c7c57f1db69393`](https://etherscan.io/address/0xB74749b2213916b1dA3b869E41c7c57f1db69393) |
| **Attacker** | MEV searcher `coffeebabe` [`0xc0ffeebabe…0000`](https://etherscan.io/address/0xc0ffeebabe000000000000000000000000000000) |
| **Attack tx** | [`0xcd6159860783d8d481cc4bf4dceddc88acdca6bb08f6445525b2904cfd75b1da`](https://etherscan.io/tx/0xcd6159860783d8d481cc4bf4dceddc88acdca6bb08f6445525b2904cfd75b1da) (block **25,914,192**) |
| **Chain / block / date** | Ethereum / fork **25,914,191** then `vm.roll(25914192)` / 2026-09 |
| **Bug class** | A data structure (red-black tree) breaks when orders are matched. Open orders fall out and count as filled |

---

## TL;DR

Secured Finance keeps its open orders in a sorted tree. If an order is no longer in the tree, the protocol believes that somebody has filled it, and pays. A mistake in the code that removes filled orders could damage the tree, so that open orders fell out too. The attacker did this twice. First, an absurd loan offer counted as accepted, which gave them a claim to 3.33 WBTC. Then a request to borrow 0.9 WBTC counted as filled, although nobody had lent the money. They withdrew **0.899 WBTC** of other users.

1. The attacker offers to lend 0.00099998 WBTC at an impossible price, plus some tiny orders ([output.txt:443](output.txt)).
2. They fill two of their tiny orders and cancel another one ([output.txt:1353](output.txt), [output.txt:2133](output.txt)).
   The tree breaks, and the impossible offer falls out.
3. `cleanUpFunds()` treats it as filled. The attacker gets a claim to **3.33 WBTC** ([output.txt:2226](output.txt)).
4. They ask to borrow 0.89999 WBTC ([output.txt:3909](output.txt)) and break the second tree in the same way.
5. `cleanUpFunds()` treats this order as filled, too, and adds **0.89999004 WBTC** to their account
   ([output.txt:5376-5405](output.txt)). They withdraw it ([output.txt:5636](output.txt)).

---

## Background

Secured Finance is a market for loans with a fixed interest rate. There is one order book for each end date.

- **LEND order:** "I give money now and want it back at the end date, with interest."
- **BORROW order:** "I want money now and pay it back at the end date."
- **Unit price:** what you pay now for 10,000 at the end date. A price of 9,500 means: 0.95 now for 1.00 later.
- **Future value:** the amount at the end date. It is `amount × 10,000 / price`.
- **TokenVault:** keeps the money of all users.

**The order tree.** Open orders are sorted by price in a **red-black tree**. Each price is a node with a parent and up to two
children. Such a tree has strict rules that keep it balanced. If you remove a node, you must repair the tree with exact steps.

**How does the protocol know if an order was filled?** It doesn't store this. It checks if the order's price is still in the
tree: start at the node and follow the parents up to the root. If this works, the order is open. If not, it was filled.
`cleanUpFunds()` then books the result.

---

## The vulnerable code

The original lines of `dropRight()` are in [patch/fix.diff](patch/fix.diff), marked with `-`. The project's code is in the
[Secured Finance repository](https://github.com/Secured-Finance/contracts).

### 1. Filled nodes are cut off without the correct repair

```solidity
// dropRight(): remove all matched nodes on the right side of the tree
self.nodes[cursor].right = 0;
uint256 parent = self.nodes[cursor].parent;
while (parent != EMPTY) {
    if (parent < cursor) {
        // Relink the nodes
        if (self.nodes[cursor].parent != parent) {
            self.nodes[cursor].parent = parent;
            self.nodes[parent].right = cursor;
            ...                                       // ⚠️ the balance of the tree isn't restored
        }
        cursor = parent;
    }
    parent = self.nodes[parent].parent;
}
...
rotateTreeToRight(self);                              // ⚠️ one fixed rotation
```

### 2. The fixed rotation

```solidity
function rotateTreeToRight(Tree storage self) internal {
    // go to the last node on the right
    if (self.nodes[cursor].right == 0 && self.nodes[cursor].left != 0) {
        ...
        self.nodes[self.nodes[cursor].left].red = false;
        self.nodes[cursor].red = true;
        rotateRight(self, cursor);
    }
```
([OrderStatisticsTreeLib.sol:678-696](patch/src/contracts/protocol/libraries/OrderStatisticsTreeLib.sol#L678-L696))

### 3. "Not in the tree" means "filled"

```solidity
function isActiveOrderId(Tree storage self, uint256 value, uint48 orderId) internal view returns (bool) {
    return orderIdExists(self, value, orderId) && exists(self, value);   // exists(): walk up to the root
}
```
([OrderStatisticsTreeLib.sol:128-152](patch/src/contracts/protocol/libraries/OrderStatisticsTreeLib.sol#L128-L152))

---

## Root cause

**The code for matching orders left a tree that broke the rules. A later, correct operation then lost open orders.**

Quantstamp's
[incident report](https://github.com/Secured-Finance/contracts/blob/develop/audits/2026-09-Quantstamp-Incident-Technical-Report.pdf)
for Secured Finance names this defect. For the lending side, it works like this:

1. The attacker's BORROW order fills their own LEND orders at 9,500 and 9,300.
2. `dropRight()` cuts both nodes off, but the tree isn't balanced any more.
3. The attacker cancels order 8. Its normal removal uses the standard repair, which expects a valid tree. In the broken tree, it cuts
   off a branch that contains open orders.
4. Order 3 is in this branch. It is open, but it can't reach the root any more. So the protocol says: filled.

**Why is order 3 so valuable?** Its price is 3 instead of about 9,500. It means: "I give 0.00099998 WBTC now and want
0.00099998 × 10,000 / 3 = **3.33 WBTC** back." Nobody would accept this. It should stay open forever. As a "filled" order, it is a
claim to 3.33 WBTC ([output.txt:2226](output.txt)).

**The money comes from the second time.** The claim is only a promise for the end date. The attacker used it as security and broke the tree of
the BORROW orders, too. There, a request for 0.89999 WBTC fell out. The only LEND order on the other side was 15 satoshis
([output.txt:4809](output.txt)). The protocol still booked the full amount as received ([output.txt:5390-5405](output.txt)).

### What is not the cause

- **The market price of the block.** The attacker traded 0.9 WBTC between two of their own accounts at the price 10,000
  ([output.txt:2449](output.txt), [output.txt:2617](output.txt)). This sets the price in this block, but it brings no money: they pay in
  0.9 and take out 0.9. Quantstamp's report doesn't blame the price. With the repaired tree, the attack already fails before
  this trade.
- **Trading with yourself.** In a correct order book, it costs only fees.
- **The flash loan.** It provides 0.91 WBTC of working capital.

---

## Preconditions

- The order book is almost empty, so that the attacker can build the tree they need.
- `TokenVault` has WBTC of other users: 0.91170963 WBTC ([output.txt:392](output.txt)).
- 0.91 WBTC from a free flash loan.

---

## Attack walkthrough

| # | Step | Amount (WBTC) | Trace |
|---|---|---:|---|
| 1 | Flash loan, deposit into the vault | 0.91 | [output.txt:400-425](output.txt) |
| 2 | LEND at price 3 (order 3) | 0.00099998 | [output.txt:443](output.txt) |
| 3 | LEND 1 satoshi at 9500, 1, 9200, 9300 and 2. Cancel the one at price 1 | | [output.txt:577-1320](output.txt) |
| 4 | **BORROW 2 satoshis at 9300: fills 9500 and 9300** | | [output.txt:1353](output.txt) |
| 5 | More tiny orders, then **cancel order 8** | | [output.txt:1570-2133](output.txt) |
| 6 | **`cleanUpFunds()`: order 3 counts as filled** | claim: 3.33326668 | [output.txt:2168-2226](output.txt) |
| 7 | Withdraw the deposit | 0.909 | [output.txt:2431](output.txt) |
| 8 | The second account lends 0.9, the first one borrows it and withdraws | 0.9 in, 0.9 out | [output.txt:2449-3019](output.txt) |
| 9 | Many BORROW orders, one of them is large | 0.89999 | [output.txt:3054-4638](output.txt), [output.txt:3909](output.txt) |
| 10 | LEND 15 satoshis, cancel some orders | | [output.txt:4809-5347](output.txt) |
| 11 | **`cleanUpFunds()`: the large BORROW order counts as filled** | +0.89999004 | [output.txt:5376-5405](output.txt) |
| 12 | Withdraw it | 0.89999104 | [output.txt:5636](output.txt) |
| 13 | Repay the flash loan | 0.91 | [output.txt:5649](output.txt) |

### Profit accounting (WBTC)

| Item | In | Out |
|---|---:|---:|
| Deposit of the flash loan | 0.91000000 | |
| First withdrawal | | 0.90900000 |
| The trade between the two accounts | 0.90000000 | 0.90000000 |
| Small deposit | 0.00000100 | |
| **Last withdrawal** | | **0.89999104** |
| **Profit** | | **0.89899004** |

The vault had 0.91170963 WBTC before and 0.01271959 WBTC after the attack ([output.txt:5666-5667](output.txt)).

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant B as Order book
    participant V as TokenVault

    A->>V: deposit 0.91 WBTC (flash loan)
    A->>B: LEND at price 3, and tiny orders
    A->>B: fill two orders, cancel one
    rect rgb(255,235,238)
    B->>B: the tree breaks, the open LEND order falls out
    B-->>A: "filled": claim to 3.33 WBTC
    end
    A->>V: withdraw 0.909 WBTC
    A->>B: BORROW 0.89999 WBTC, and tiny orders
    A->>B: fill some orders, cancel some
    rect rgb(255,235,238)
    B->>B: the open BORROW order falls out
    B-->>A: "filled": +0.89999 WBTC, but nobody lent it
    end
    A->>V: withdraw 0.89999 WBTC of other users
```

```mermaid
flowchart LR
    M["Matched orders are cut off<br/>without a correct repair"] --> I["The tree breaks its rules"]
    I --> C["A normal cancel repairs<br/>the wrong place"]
    C --> D["Open orders lose<br/>the way to the root"]
    D --> F["The protocol says: filled"]
    F --> P["Payment without<br/>a second side"]

    style M fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style D fill:#fff3e0,stroke:#ef6c00
    style P fill:#ffcdd2,stroke:#c62828
```

---

## Remediation

1. **Use one tested function to remove a node.** A red-black tree is difficult. A shorter special version for "remove many" must
   give exactly the same result.
2. **Store the state of an order.** "Filled" should be written down when it happens. It shouldn't be guessed from a missing node.
3. **Check both sides.** The amount booked for borrowers must be equal to the amount booked for lenders. Here, 15 satoshis were on one
   side and 0.89999 WBTC on the other.
4. **Test with random orders.** Insert, fill and cancel thousands of random orders and check the rules of the tree after each
   step. Our test for the patch does this, and the original code fails.
5. **Reject absurd prices.** An order at price 3 helps no honest user.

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

**Provenance.** Secured Finance's own incident report by Quantstamp ([2026-09-Quantstamp-Incident-Technical-Report.pdf](https://github.com/Secured-Finance/contracts/blob/develop/audits/2026-09-Quantstamp-Incident-Technical-Report.pdf)) names a single defect: the red-black tree rebalancing in `OrderStatisticsTreeLib`'s order-matching `dropRight` (a faulty `rotateTreeToRight`) detaches a still-live order, which is then settled as filled. The report does not blame `getMarketUnitPrice` or same-block pricing, and on the patched tree the attack already fails at its first `cleanUpFunds`, before the par self-trade. The protocol's fix commit [5bb5128](https://github.com/Secured-Finance/contracts/commit/5bb5128417d9f13456322df734a35f0aa3ee5f71) ("improve red-black tree balance handling in drop operations") rewrites the drop operations with a custom black-height rebalancer and also hardens `remove`, `removeFixup` and `insertFixup`. That is 620 changed lines, too large for a minimal patch, and the report notes it is not deployed on any live branch. This patch is our own smaller change that removes the same cause: each matched node is deleted with the library's own red-black delete (the same steps `remove` takes for a node with at most one child). A scratch harness ran 5,000 random sequences of 80 inserts, cancels and drops against it; the tree stayed a valid red-black tree and every order's active flag matched a model, while the original code fails the same check. The tree is also inlined into `OrderBookLogic` (`0x05e7…21b5`), which uses it only for the Itayose opening auction; this attack never reaches it, so only `OrderActionLogic` is replaced.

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
