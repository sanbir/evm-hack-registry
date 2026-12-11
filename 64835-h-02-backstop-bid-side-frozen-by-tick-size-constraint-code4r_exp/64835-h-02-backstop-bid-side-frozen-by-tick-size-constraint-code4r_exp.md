# GTE: Non-strict crossing check traps min-tick backstop bids

> **Vulnerability classes:** vuln/locked-funds · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r.md -->

## Root cause

if (ds.getBestAsk() <= newOrder.price) uses a non-strict <=, so a backstop bid at the minimum tick is treated as crossing a min-tick ask and reverts, permanently freezing backstop bid placement at that level.

```solidity

    function _executeBuyOrder(Book storage ds, Order memory newOrder, TiF tif) internal {
        // if price crosses the book
        if (ds.getBestAsk() <= newOrder.price) { // @> CLOBLib.sol:231 non-strict `<=` traps the min-tick bid against a min-tick ask
            if (tif == TiF.MOC) revert PostOnlyOrderWouldBeFilled();
        }
```

## Why it's exploitable here

An attacker parks a SELL backstop maker (MOC) at price == tickSize, so getBestAsk() == tickSize; every legal backstop BID is a positive multiple of tickSize (minimum == tickSize == bestAsk), so the non-strict `getBestAsk() <= newOrder.price` post-only crossing rule always fires and reverts PostOnlyOrderWouldBeFilled — no backstop bid can ever be posted, permanently freezing the backstop bid side (liquidation-engine liveness DoS).

## Attack path

```mermaid
flowchart TD
  S0["Place a new order"]
  S1["Non-strict crossing check bug"]
  S2["Raise best-bid marker"]
  S3["Increment resting bid count"]
  S4["Execute a sell order"]
  H["if (ds.getBestAsk() <= newOrder.price) uses a non-strict <=, so a back"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L109** — Place a new order: Setup: entry point that posts `newOrder` into the book, routing bids through the post-only crossing check below.
2. **L124** — Non-strict crossing check bug: The post-only guard uses `<=`, so a bid priced exactly at the best ask (both at min tick) is wrongly seen as crossing and reverts; should be `<`.
3. **L128** — Raise best-bid marker: Updates `bidMax` when this bid is the new highest — code that never runs because the crossing check above reverts first.
4. **L129** — Increment resting bid count: Bumps `numBids` to record the posted bid, also unreachable for a min-tick backstop bid due to the revert.
5. **L132** — Execute a sell order: Setup: handles the SELL side; the attacker uses it to park a min-tick maker ask that pins `getBestAsk()` to `tickSize`.
6. **L151** — Place-order library overload: Setup: a second `placeOrder` overload in the order-book library.
7. **L224** — Initialize best-bid to zero: Setup: resets `bidMax` to its minimum value when the book is first created.

## Fix

**Give post-only backstop bids a one-tick buffer against the best ask.** In
`CLOBLib._executeBuyOrder`, a post-only bid on the BACKSTOP book now counts as crossing only
when it is priced above the best ask (`getBestAsk() < newOrder.price`); since prices are tick
multiples, that means at least one tick through the ask. `placeOrder` passes the `bookType` it
already receives down to `_executeBuyOrder`. Standard-book bids keep the non-strict `<=` check,
the sell path is unchanged, and no state or external function changes.

```diff
-        if (newOrder.side == Side.BUY) _executeBuyOrder(ds, newOrder, newOrder.tif);
+        if (newOrder.side == Side.BUY) _executeBuyOrder(ds, newOrder, newOrder.tif, bookType);
         else _executeSellOrder(ds, newOrder, newOrder.tif);
     }
 
-    function _executeBuyOrder(Book storage ds, Order memory newOrder, TiF tif) internal {
+    function _executeBuyOrder(Book storage ds, Order memory newOrder, TiF tif, BookType bookType) internal {
         // if price crosses the book
-        if (ds.getBestAsk() <= newOrder.price) { // @> CLOBLib.sol:231 non-strict `<=` traps the min-tick bid against a min-tick ask
+        if (bookType == BookType.BACKSTOP ? ds.getBestAsk() < newOrder.price : ds.getBestAsk() <= newOrder.price) { // FIX: one-tick buffer, a post-only backstop bid may rest AT the best ask
             if (tif == TiF.MOC) revert PostOnlyOrderWouldBeFilled();
         }
```

**Why it stops the exploit.** The attack parks a backstop SELL at `tickSize` (1e15), so
`getBestAsk()` is 1e15, which is also the lowest legal bid price. With the buffer, a backstop BUY
at 1e15 is not crossing (`1e15 < 1e15` is false), so it posts: `numBids` becomes 1 and the best
bid is 1e15. The bid side can no longer be frozen by a min-tick ask. The PoC's `run()` requires
that bid to revert, so on the patched code it reverts with
`min-tick backstop bid should be frozen` and 0 FROZEN-BID is marked at the sink (5,000 on the
original code). A backstop bid priced above the best ask still reverts with
`PostOnlyOrderWouldBeFilled`.

**Provenance.** Code4rena's report for GTE Perps (H-02,
[report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad)) recommends adding a
one-tick buffer for post-only backstop orders. The report lists no sponsor fix or mitigation
review for H-02, so the patch implements that recommendation. It is scoped to the backstop book
because there a post-only bid at the ask price does not get matched against other makers, while
on the standard book such a bid really would be filled. The sell side is left alone: an ask can
always be placed one tick above any best bid, so it has no comparable trap. The PoC file's own
`CLOBLibFixed`/`BackstopMarketFixed` (a strict check on both sides for every book, used by its
control test) is unchanged and is not this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r.sol](patch/src/test/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r.sol);
[test/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r_patch.sol](test/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_backstopBidFrozenAtMinTick` (control, original code) | PASS: ask parked at 1e15, the 1e15 backstop bid reverts, 5,000 FROZEN-BID marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `min-tick backstop bid should be frozen`; 0 marked; replaying the attacker's ask then a 1e15 bid posts it (`numBids` 1, best bid 1e15) |
| `test_patched_postOnlyStillRejectsCrossingBackstopBids` (functionality) | PASS: with the best ask at 2e15, a 3e15 bid still reverts `PostOnlyOrderWouldBeFilled`; bids at 2e15 and 1e15 post; off-grid, zero-price and non-MOC backstop orders are still rejected |
| `test_patched_standardBookKeepsStrictPostOnly` (functionality) | PASS: on the standard book a post-only bid at the ask still reverts; a bid below it posts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the crossing check while the
min-tick backstop bid is being placed.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An attacker parks a SELL backstop maker (MOC) at price == tickSize, so getBestAsk() == tickSize; every legal backstop BID is a positive multiple of tickSize (minimum == tickSize == bestAsk), so the non-strict `getBestAsk() <= newOrder.price` post-only crossing rule always fires and reverts PostOnlyOrderWouldBeFilled — no backstop bid can ever be posted, permanently freezing the backstop bid side (liquidation-engine liveness DoS).**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
