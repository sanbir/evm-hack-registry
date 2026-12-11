# Talentir — canceling order B locks order A's 100 TOKEN

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_exp.sol](test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde.md -->
<!-- date: 2024-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — canceling order B unlinks order A and locks its **100 TOKEN** escrow |
| **Protocol** | Talentir `TalentirMarketplaceV1` |
| **Vulnerable code** | `_removeOrder` calls `pop(false)` instead of removing the requested id |
| **Bug class** | The price list drops the oldest order |
| **Finding** | Quantstamp (Zeeshan Meghji) — Talentir marketplace · id 60731 |
| **Report** | [Quantstamp Talentir](https://certificate.quantstamp.com/full/talentir-token-marketplace/08aae35f-7537-45ef-ae98-0dc5c0e1abe1/index.html) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde.md) |
| **Status** | Fixed in commit `29e5bc9a` by removing the specific order id. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`_addOrder` pushes new ids to the front of `orderList[price]`. `_removeOrder` always `pop(false)`, which removes the tail. The tail is the oldest order.

The maker places order A for **100 TOKEN**, then order B for **40 TOKEN**, at the same price. Canceling B refunds the **40 TOKEN** and pops A. A is marked off-book without a refund. `cancelOrder(A)` then reverts because A is not on the book. The market still holds **100 TOKEN**.

`getBestOrder` returns B, which is already inactive. The book no longer contains the order that still has escrow.

The control removes the requested id. Canceling B leaves A on the book, and a second cancel returns the **100 TOKEN**.

## The vulnerable code

```solidity
token.transfer(msg.sender, o.amount);
// @> VULN: pop(false) drops the tail, not this order id
uint256 removed = _popBack(o.price);
if (removed != orderId) orders[removed].onBook = false;
```

## Preconditions

- Two orders share a token, a price, and a side.
- A was inserted first, so it is the tail after B is pushed to the front.
- Escrow is returned only for the order id the caller passed. The popped id is only unlinked.

## Attack walkthrough

1. `addOrder` escrows **100 TOKEN** as order A.
2. `addOrder` escrows **40 TOKEN** as order B. The list is `[B, A]`.
3. `cancelOrder(B)` refunds **40 TOKEN** and pops the tail.
4. The popped id is A. A is no longer on the book. Its **100 TOKEN** stays.
5. `cancelOrder(A)` reverts. `getBestOrder` returns B.

Control: cancel B removes B only. Cancel A then returns the **100 TOKEN**, and the market balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["Order A escrows 100 TOKEN"] --> B["Order B is pushed in front for 40 TOKEN"]
  B --> C["The maker cancels B"]
  C --> D["B is refunded 40 TOKEN"]
  D --> E["pop of the tail unlinks A"]
  E --> F["A cannot be canceled and 100 TOKEN stays in the market"]
```

## Impact

The maker who cancels the newer **40 TOKEN** order loses access to the older **100 TOKEN** escrow. That **100 TOKEN** stays in the marketplace. The best order left on the book is the one that was just canceled.

## Remediation

Walk the price list until the id matches the order being removed, and refund that id only.

## Fix

**Remove the canceled order's own id from the price list.** `cancelOrder` now deletes `orderId`
from `lists[price]` and shifts the later entries down, so the other orders keep their time
priority, instead of popping the tail and unlinking whichever order sits there. The `_popBack`
helper, now unused, becomes `_removeId`. Storage layout and the external interface are unchanged.
This is the fix Talentir shipped
([commit 29e5bc9a](https://github.com/Talentir/talentir-contracts/commit/29e5bc9a49f3af07714752fc458398b1052e8459)):
`orderList[price].pop(false)` became `orderList[price].remove(_orderId)`.

```diff
         token.transfer(msg.sender, o.amount);
-        // @> VULN: pop(false) drops the tail, not this order id
-        uint256 removed = _popBack(o.price);
-        if (removed != orderId) orders[removed].onBook = false;
+        // @> FIX: remove this order id from the price list, not the tail
+        _removeId(o.price, orderId);
     }
 
-    function _popBack(uint256 price) internal returns (uint256 id) {
+    function _removeId(uint256 price, uint256 id) internal {
         uint256[] storage list = lists[price];
-        id = list[list.length - 1];
+        uint256 i;
+        while (list[i] != id) i++;
+        for (; i + 1 < list.length; i++) list[i] = list[i + 1];
         list.pop();
     }
```

**Why it stops the exploit.** The list is `[B, A]` when the maker cancels B. The patched
`cancelOrder` refunds B's **40 TOKEN** and removes B's id, leaving `[A]`. A is never touched: it
stays active and on the book, and `getBestOrder` returns A. The PoC's run requires A to have been
unlinked, so it reverts with `A stayed on the book` and nothing is locked in the market (the
vulnerable run leaves **100 TOKEN** stranded). In the honest flow, canceling A afterwards returns
its **100 TOKEN** and the market balance is 0.

**Provenance.** Talentir's commit replaces `pop(false)` with `remove(_orderId)` on its doubly
linked list. The PoC models that list as an array with push-front and pop-back helpers, so the
patch replaces the `_popBack` call with an order-preserving removal of the requested id, the array
equivalent of a linked-list `remove`. This matches Quantstamp's recommendation to walk the list
until the matching id. The control contract `MarketFixed` in the PoC uses swap-and-pop, which
also removes the right id but reorders the remaining orders; the patch keeps the time priority
that `getBestOrder` relies on.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde.sol](patch/src/test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde.sol);
[test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_patch.sol](test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_patch.sol)
runs the same `Exploit` against it.

```bash
cd 60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cancel_b_locks_order_a` (control, original code) | PASS: 40 TOKEN refunded, 100 TOKEN stuck in the market, best order is the canceled B |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `A stayed on the book`; market holds 0, maker keeps 140 TOKEN |
| `test_patched_cancelRemovesOnlyTheRequestedOrder` (functionality) | PASS: canceling B leaves A on the book as best order; canceling A returns its 100 TOKEN |
| `test_patched_middleRemovalKeepsTimePriority` (functionality) | PASS: removing the middle of three orders keeps the oldest first and the next one after it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed market. "Go to the fix" stops on the `_removeId` call in
`cancelOrder` that removes only B.

## Sources

- [AuditVault finding 60731](https://github.com/Auditware/AuditVault/blob/main/findings/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde.md)
- [Quantstamp Talentir certificate](https://certificate.quantstamp.com/full/talentir-token-marketplace/08aae35f-7537-45ef-ae98-0dc5c0e1abe1/index.html)

### Taxonomy

- `severity/high`
- `vuln/logic/incorrect-state-transition` · `vuln/logic/state-update`
