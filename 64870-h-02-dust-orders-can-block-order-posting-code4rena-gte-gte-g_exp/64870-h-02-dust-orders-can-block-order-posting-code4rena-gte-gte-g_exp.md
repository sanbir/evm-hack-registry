# GTE: A maker order ground to a sub-minimum one-lot dust rests at the front of the book; a subse

> **Vulnerability classes:** vuln/locked-funds · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g.md -->

## Root cause

A maker order ground to a sub-minimum one-lot dust rests at the front of the book; a subsequent healthy taker fill first matches the dust, computing quoteDelta = baseDelta*price/baseSize == 0, so totalQuoteSent stays 0 and the fill reverts with ZeroCostTrade — the taker is denied execution and the real liquidity resting behind the dust is unreachable (permanent liveness DoS/griefing at that price 

```solidity
        }

        if (orderRemoved) ds.removeOrderFromBook(makerOrder);
        else makerOrder.amount -= matchData.baseDelta; // @> no min-amount re-check: leaves a sub-minimum DUST order resting at the front of the book
    }

```

## Why it's exploitable here

A maker order ground to a sub-minimum one-lot dust rests at the front of the book; a subsequent healthy taker fill first matches the dust, computing quoteDelta = baseDelta*price/baseSize == 0, so totalQuoteSent stays 0 and the fill reverts with ZeroCostTrade — the taker is denied execution and the real liquidity resting behind the dust is unreachable (permanent liveness DoS/griefing at that price level).

## Attack path

```mermaid
flowchart TD
  S0["Order-ID counter helper"]
  S1["Credit quote to maker"]
  S2["Best price from tree"]
  S3["Post order onto book"]
  S4["Delete emptied ask limit"]
  H["A maker order ground to a sub-minimum one-lot dust rests at the front "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L73** — Order-ID counter helper: Setup: increments and returns a monotonic counter used to assign order IDs.
2. **L164** — Credit quote to maker: Setup: credits filled quote-token proceeds back to the maker's account.
3. **L261** — Best price from tree: Setup: returns the smallest key in the red-black tree — the front-of-book price where the dust order will rest.
4. **L364** — Post order onto book: Setup: inserts a resting maker order at its price level, including the sub-minimum dust lot the attacker leaves.
5. **L431** — Delete emptied ask limit: Setup: clears an ask price level once its last order is removed.
6. **L528** — Initialize market book: Setup: configures the book's market parameters at creation.
7. **L687** — Fill against dust maker: Matches the front dust maker, cutting its tiny `amount` by `baseDelta`; the sub-minimum lot makes quoteDelta==0 and the fill reverts ZeroCostTrade — no dust guard.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A maker order ground to a sub-minimum one-lot dust rests at the front of the book; a subsequent healthy taker fill first matches the dust, c**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Remove a maker order whose remainder falls below the minimum order size.** After a partial
fill, `_matchIncomingOrder` now checks the maker order's remaining amount; if it is below
`minLimitOrderAmountInBase`, the order is removed from the book and the remainder is refunded to
its maker, the same way an expired order is refunded. Nothing else changes: no storage, no
external interface, and the matching arithmetic is untouched.

```diff
         if (orderRemoved) ds.removeOrderFromBook(makerOrder);
-        else makerOrder.amount -= matchData.baseDelta; // @> no min-amount re-check: leaves a sub-minimum DUST order resting at the front of the book
+        else makerOrder.amount -= matchData.baseDelta;
+        // FIX: a partial fill must not leave a sub-minimum DUST order resting on the book
+        if (!orderRemoved && makerOrder.amount < ds.settings().minLimitOrderAmountInBase) _removeDustOrder(ds, makerOrder);
     }
 
+    /// @dev FIX: removes a maker order whose remainder fell below `minLimitOrderAmountInBase`,
+    ///      refunding the remainder to the maker the same way an expired order is refunded
+    function _removeDustOrder(Book storage ds, Order storage order) internal {
+        if (order.side == Side.SELL) TransientMakerData.addBaseToken(order.owner, order.amount);
+        else TransientMakerData.addQuoteToken(order.owner, ds.getQuoteTokenAmount(order.price, order.amount));
+
+        ds.removeOrderFromBook(order);
+    }
+
```

**Why it stops the exploit.** The attack needs a one-lot order (1e6 base) left at the head of
the price level, so that the next taker's first match prices to 0 quote. With the fix, the
grinding fill (999e6 base for 99 quote units) leaves maker A below the 1e9 minimum, so A's order
is removed and its 1e6 base refunded; maker B's full order becomes the head. The same 10-lot fill
then matches B directly, 1e7 base for 1 quote unit, so `ZeroCostTrade` is not raised. The
exploit's own `require(blocked)` reverts with `PoC failed: dust did not block the incoming fill`,
and no blocked order is recorded.

**Provenance.** The fix is the Code4rena report's recommended mitigation for H-02
([report](https://code4rena.com/reports/2025-07-gte-spot-clob-and-router)): "Consider removing
orders if the amount after matching is lower than `minLimitOrderAmountInBase`." The published
report shows no sponsor fix commit, so the patch implements that recommendation. One addition:
a removed order still holds the maker's tokens, so its remainder is credited back to the maker
(base for an ask, quote for a bid), as `_removeExpiredAsk` already does. The PoC's own
`CLOBFixed` control removes the order without that refund. A side effect of the rule is that any
partial fill which leaves a remainder below the minimum removes it, including an order posted at
exactly the minimum (maker B in the test).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g.sol](patch/src/test/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g.sol);
[test/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g_patch.sol](test/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dustOrderBlocksIncomingFill` (control, original code) | PASS: maker A ground to 1e6 base (1 lot, minimum 1e9); the 10-lot fill reverts `ZeroCostTrade`; 1 blocked order recorded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `PoC failed: dust did not block the incoming fill`; no fill blocked, no blocked order recorded |
| `test_patched_dustRemovedAndFillExecutes` (attack steps, patched code) | PASS: after the grinding fill (99 quote) the head is maker B's 1e9 order, one ask left, open interest 1e9; the 10-lot fill executes for 1 quote unit |
| `test_patched_partialAndFullFillsStillWork` (functionality) | PASS: remainders of 3e9 and exactly 1e9 keep resting; a 2e9 fill across two makers pays 200 quote and empties the book with zero open interest |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed CLOB. "Go to the fix" stops on the new check that removes maker A's
one-lot remainder instead of leaving it at the head of the book.
