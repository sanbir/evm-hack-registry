# GTE CLOB — amend bypasses maxLimitsPerTx

> **Vulnerability classes:** dos-resistance · temporary · account-ownership

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx_exp.sol](test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx.md -->
<!-- date: 2025-07 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · genome: `dos-resistance` · `temporary` · `frozen-funds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — unlimited price-level churn per tx; DOS protection bypass |
| **Protocol** | [GTE CLOB](https://code4rena.com/reports/2025-07-gte-spot-clob-and-router) |
| **Vulnerable code** | `CLOB.amend` missing `incrementLimitsPlaced` |
| **Bug class** | Incomplete rate-limit on book mutations |
| **Finding** | Code4rena 2025-07 GTE · #64871 · H-03 · eightzerofour |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-07-gte-spot-clob-and-router) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `postLimitOrder` enforces `maxLimitsPerTx` via `incrementLimitsPlaced`.
2. `amend` to a new price creates a new book position without incrementing.
3. Attacker posts up to the cap, then amends unlimited times in one tx.
4. HARM: order-book flooding / DOS protection bypass.

---

## The vulnerable code

```solidity
function amend(...) external {
    // @> VULN: no incrementLimitsPlaced when price/side changes
    return _processAmend(ds, order, args);
}
```

**Fix:** call `incrementLimitsPlaced` when `price` or `side` changes.

---

## Root cause

Amend-to-new-price is operationally a new limit placement but not rate-limited.

---

## Preconditions

- Ability to post at least one limit order.
- `maxLimitsPerTx` configured (DOS guard present).

---

## Attack walkthrough

1. Post `maxLimitsPerTx` orders (third post reverts).
2. Amend first order across 50 prices in the same tx.
3. Limits counter stays at 2; book sees 50 new levels.

---

## Diagrams

```mermaid
flowchart TD
  P["postLimitOrder increments limit"] --> Cap["maxLimitsPerTx reached"]
  Cap --> A["amend to new prices unlimited"]
  A --> Flood["Order book flooded"]
```

---

## Impact

Bypasses the protocol's per-tx order-book spam protection.

---

## Fix

**Count an amend to a new price against maxLimitsPerTx.** `amend()` now calls
`incrementLimitsPlaced(msg.sender)`, the check `postLimitOrder()` already runs, whenever the
amendment moves the order to a new price. Amount-only amends stay free. No storage variable,
signature or other function changes; the stale `VULN` comment is replaced.

```diff
     function amend(address account, uint256 orderId, uint256 newPrice, uint256 newAmount) external {
-        // @> VULN: no call to incrementLimitsPlaced() — price/side change is free unlimited
-        // FIX: if (order.price != newPrice) incrementLimitsPlaced(msg.sender);
+        // A price change moves the order to a new book position: it counts against maxLimitsPerTx.
 
         Order storage order = orders[orderId];
         if (!order.exists) revert OrderMissing();
         if (order.owner != account) revert Unauthorized();
 
         uint256 oldPrice = order.price;
         if (oldPrice != newPrice) {
+            incrementLimitsPlaced(msg.sender); // FIX: a new book position is a new limit placement
             // effectively creates a new order book position
             if (ordersAtPrice[oldPrice] > 0) ordersAtPrice[oldPrice] -= 1;
             order.price = newPrice;
```

**Why it stops the exploit.** The attack posts two orders, which fills the cap of 2 limits per
transaction, then amends the first order across 50 new prices. With the fix, the first amend
(price 100 → 200) already counts as a third placement, so `incrementLimitsPlaced` reverts with
`LimitsPlacedExceedsMax`. `run()` does not catch it, so the transaction reverts: no amend lands
and no new price level is touched (`distinctPricesTouched` stays 0 instead of reaching 52).

**Provenance.** This is the mitigation recommended in the Code4rena report (H-03,
[report](https://code4rena.com/reports/2025-07-gte-spot-clob-and-router)): call
`incrementLimitsPlaced` in `_processAmend` when the side or price changes, and leave amount-only
amends unchecked. The report carries no sponsor fix commit for this finding and none was found.
The PoC's reduced CLOB has no order side, so the check here is on a price change only.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx.sol](patch/src/test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx.sol);
[test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx_patch.sol](test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 50 free amends after the cap, limits counter stays at 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `LimitsPlacedExceedsMax`; 0 amends, 0 price levels touched |
| `test_patched_amendToNewPriceCountsAgainstCap` | PASS: at the cap, one amend to a new price reverts and the order stays at 100 |
| `test_patched_honestAmendsStillWork` | PASS: a price move within the cap works and uses one slot; an amount-only amend at the cap is free |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed CLOB. "Go to the fix" stops on the new `incrementLimitsPlaced` call
in `amend()`, which reverts on the first amend.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx.md
- Report: https://code4rena.com/reports/2025-07-gte-spot-clob-and-router
- Repo@commit: https://github.com/code-423n4/2025-07-gte-clob/blob/9f06332ebd4cfe2577d9eae81aeb58d3662ffccd/contracts/clob/CLOB.sol#L390
