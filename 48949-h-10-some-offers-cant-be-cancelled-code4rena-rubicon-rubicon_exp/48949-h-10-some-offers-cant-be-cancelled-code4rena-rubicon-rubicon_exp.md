# Rubicon — Some offers can't be cancelled

> **Vulnerability classes:** wrong-condition · locked-funds · cross-contract-state-consistency

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon_exp.sol](test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — maker's `pay_gem` locked forever; cancel reverts with `"can't hide"` |
| **Protocol** | [Rubicon](https://rubicon.finance) — `RubiconMarket` / `SimpleMarket` |
| **Vulnerable code** | `SimpleMarket.offer` (6-arg) never inserts into `_rank`/`_near`; `RubiconMarket.cancel` requires sorted or hidden |
| **Bug class** | Wrong condition / cross-contract state consistency — cancel assumes book insertion that SimpleMarket.offer never performs |
| **Finding** | Code4rena 2023-04-rubicon · #48949 · H-10 · reporter **carrotsmuggler** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon.md) |
| **Status** | Confirmed by sponsor. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `SimpleMarket.offer(pay, payGem, buy, buyGem, owner, recipient)` creates an offer **without** inserting it into the sorted `_rank` list or the unsorted `_near` list.
2. `RubiconMarket.cancel` overrides the base cancel and requires the offer to be sorted **or** successfully `_hide`d from `_near`.
3. For a SimpleMarket offer, `isOfferSorted` is false and `_hide` returns false → `require(_hide(id), "can't hide")` reverts.
4. Maker cannot cancel; `pay_gem` stays locked in the market.

---

## The vulnerable code

```solidity
function cancel(uint256 id) external returns (bool success) {
    require(offers[id].owner == msg.sender, "not owner");
    if (isOfferSorted(id)) {
        // unsort path…
    } else {
        // @> VULN: SimpleMarket offers are neither sorted nor on the unsorted list
        require(_hide(id), "can't hide");
    }
    // refund pay_gem…
}
```

**Fix:** override the 6-arg `offer` in `RubiconMarket` to route through the sorted `offer(..., pos, rounding, owner, recipient)` path that inserts into `_rank`.

---

## Root cause

Cancel was upgraded in `RubiconMarket` to maintain the order book, but the SimpleMarket 6-arg `offer` API was left un-overridden. Offers created through that API never enter `_rank` or `_near`, so the cancel bookkeeping invariants always fail.

---

## Preconditions

- User places an offer via the SimpleMarket 6-arg `offer` (used in protocol tests / legacy API).
- User later calls `cancel` on that offer id.

---

## Attack walkthrough

1. Maker approves and calls `market.offer(90e18, pay, 100e18, buy, maker, maker)`.
2. Offer id is created; `pay` tokens sit in the market; no `_rank`/`_near` entry.
3. Maker calls `cancel(id)` → `"can't hide"` → tokens remain locked.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Maker
    participant Market as RubiconMarket
    Maker->>Market: offer via SimpleMarket API
    Note over Market: offer stored but NOT in _rank or _near
    Maker->>Market: cancel(id)
    Market->>Market: isOfferSorted = false
    Market->>Market: _hide returns false
    Market-->>Maker: revert "can't hide"
    Note over Maker,Market: pay_gem locked forever
```

---

## Impact

Makers who use the SimpleMarket `offer` API permanently lock their `pay_gem`. Confirmed by Rubicon (`daoio`).

---

## Taxonomy

- `genome: wrong-condition`, `locked-funds`, `cross-contract-state-consistency`
- `severity/high` · `sector/token` · `platform/code4rena`

---

## Fix

**Route the 6-arg offer through the sorted order book.** The SimpleMarket-style
`offer(pay_amt, pay_gem, buy_amt, buy_gem, owner, recipient)` now inserts the new offer into the
sorted book with `_sort(id)`, so `cancel` finds it sorted. This is the fix Rubicon shipped: its
deployed `RubiconMarket` overrides that overload to call the sorted
`offer(..., 0, true, owner, recipient)` path ([verified implementation on Optimism](https://optimistic.etherscan.io/address/0xd4dcb4e92b0f434f1297d5239a3aad875e25f675#code)).
The PoC's market had no sorted insertion at all and only a stub for the sorted `cancel` branch,
so the patch also adds the minimal sorted list that path needs: `_sort` and `_unsort` modelled on
Rubicon's, with one `_prev` mapping appended after the existing state. The interface and the
existing storage layout are unchanged.

```diff
     function offer(
         ...
         offers[id] = OfferInfo({ ... });
-        // BUG: SimpleMarket.offer does NOT call _sort / _insert into _rank or _near.
-        // Only RubiconMarket's longer offer(...) path would insert into the book.
+        _sort(id); // FIX: insert the new offer into the sorted book (_rank/_best)
+        // (matching is not modelled here; the sorted path's insertion is what cancel relies on)
         emit LogMake(id, pay_gem, pay_amt, buy_gem, buy_amt, msg.sender);
     }
@@
     function cancel(uint256 id) external returns (bool success) {
         require(offers[id].owner == msg.sender, "not owner");
         if (isOfferSorted(id)) {
-            // would unsort then hide — path not taken for SimpleMarket offers
-            _rank[id] = 0;
-            if (_best[offers[id].pay_gem][offers[id].buy_gem] == id) {
-                _best[offers[id].pay_gem][offers[id].buy_gem] = 0;
-            }
+            // FIX: this path is now taken, so unlink the offer properly (RubiconMarket._unsort)
+            require(_unsort(id));
         } else {
@@
+    // FIX: the sorted book that the 6-arg offer now uses, modelled on RubiconMarket._sort/_find/_unsort.
+    // _rank[id] = next higher offer, _prev[id] = next lower offer, _best = highest offer of the pair.
+    mapping(uint256 => uint256) public _prev; // appended after all existing state: layout unchanged
+
+    function _isPricedLtOrEq(uint256 low, uint256 high) internal view returns (bool) {
+        return offers[low].buy_amt * offers[high].pay_amt >= offers[high].buy_amt * offers[low].pay_amt;
+    }
+
+    function _sort(uint256 id) internal {
+        OfferInfo memory o = offers[id];
+        // _find: the lowest offer priced at or above id (0 = id becomes the best offer)
+        uint256 top = _best[o.pay_gem][o.buy_gem];
+        uint256 pos = 0;
+        while (top != 0 && _isPricedLtOrEq(id, top)) {
+            pos = top;
+            top = _prev[top];
+        }
+        uint256 prevId;
+        if (pos != 0) {
+            prevId = _prev[pos];
+            _prev[pos] = id;
+            _rank[id] = pos;
+        } else {
+            prevId = _best[o.pay_gem][o.buy_gem];
+            _best[o.pay_gem][o.buy_gem] = id;
+        }
+        if (prevId != 0) {
+            _rank[prevId] = id;
+            _prev[id] = prevId;
+        }
+    }
+
+    function _unsort(uint256 id) internal returns (bool) {
+        OfferInfo memory o = offers[id];
+        uint256 next = _rank[id];
+        uint256 prevId = _prev[id];
+        if (id != _best[o.pay_gem][o.buy_gem]) {
+            require(_prev[next] == id);
+            _prev[next] = prevId;
+        } else {
+            _best[o.pay_gem][o.buy_gem] = prevId;
+        }
+        if (prevId != 0) {
+            require(_rank[prevId] == id);
+            _rank[prevId] = next;
+        }
+        _rank[id] = 0;
+        _prev[id] = 0;
+        return true;
+    }
 }
```

**Why it stops the exploit.** The harm needs an offer that is neither in the sorted book nor in
the unsorted list, so `cancel` falls through to `require(_hide(id), "can't hide")`. With the fix
the maker's 90 PAY offer becomes the best offer of its pair, `isOfferSorted` is true, `cancel`
unlinks it and refunds the 90 PAY. The run's own check that the cancel fails
(`require(!cancelled, "cancel should fail")`) then reverts, so the market ends with 0 PAY and the
maker keeps its 90 PAY. Replaying the same steps without that check, the cancel returns `true`
and the maker is refunded in full.

**Provenance.** Code4rena's recommendation is to override SimpleMarket's 6-arg `offer` in
`RubiconMarket` with a call to `offer(pay_amt, pay_gem, buy_amt, buy_gem, 0, true, owner, recipient)`.
Rubicon confirmed the finding and shipped that override: it is in the verified `RubiconMarket`
implementation behind the Optimism market proxy `0x7a512d3609211e719737E82c7bb7271eC05Da70d`,
where the sorted path is `_matcho` → `super.offer` → `_sort`. No public fix commit was found
(`RubiconDeFi/rubi-protocol-v2` has no commits after the audit). The PoC flattens SimpleMarket
and RubiconMarket into one contract, so the patch calls `_sort` at the end of the 6-arg `offer`
instead of adding an override; order matching is not modelled. `_sort`, `_unsort` and
`_isPricedLtOrEq` follow Rubicon's `_sort`/`_find`/`_unsort` with the model's `_rank` as the
"next higher" pointer and an appended `_prev` as the "next lower" pointer.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon.sol](patch/src/test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon.sol);
[test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon_patch.sol](test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_offersCantBeCancelled` (control, original code) | PASS: 90 PAY stays in the market, the maker holds 0, direct `cancel` reverts with `can't hide` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `cancel should fail`; replayed, the offer is sorted, `cancel` returns `true`, the maker gets 90 PAY back and the market holds 0 |
| `test_patched_sortedBookCancelAnyOffer` (functionality) | PASS: three offers kept in price order; cancelling the middle, best and last offer relinks the book and refunds 10 PAY each; a non-owner cancel reverts with `not owner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed market. "Go to the fix" stops on the `_sort(id)` call that puts the
offer into the sorted book.

## Sources

- [AuditVault finding #48949](https://github.com/Auditware/AuditVault/blob/main/findings/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · `contracts/RubiconMarket.sol` (offer L511, cancel L871)
