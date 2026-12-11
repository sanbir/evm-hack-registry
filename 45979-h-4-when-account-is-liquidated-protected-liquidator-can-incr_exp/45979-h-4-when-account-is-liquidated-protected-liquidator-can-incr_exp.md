# Perennial: a protected liquidation stores a 2**62-1 long and takes the maker cash

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 2**62-1 units of maker cash paid to the liquidated account |
| **Vulnerable contract** | `Market.liquidate` / `_validateProtection` |
| **Attacker EOA** | `0x4597900000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Pending full close passes protection, and the new long is not required to shrink |

## TL;DR

`_validateProtection` returns true when `pending.negative` equals the latest magnitude. The old "position may only decrease" check is gone, so a liquidator replaces a size-10 pending close with a long of `2**62-1`. Doubling the price marks that notional for the entire maker deposit. Settlement pays it out. The fixed path rejects any larger long and the cash stays in the market.

## Background

Sherlock's January 2025 Perennial V2 update contest, issue 32, reported by panprog. A pending full close used to be liquidated by closing. The audited check only asks whether the pending negative equals the latest magnitude, and protected orders skip margin checks. Equilibria restored the decrease requirement in perennial-v2 pull 554.

## The vulnerable code

```solidity
if (!context.pendingLocal.neg().eq(context.latestPositionLocal.magnitude())) return false; // no pending zero-cross, liquidate with full close
if (L.maintained) return false;
// @> VULN: pending.negative == latest magnitude passed the check, so the liquidation stores a larger long
L.latestMagnitude = newLong;
L.entryPrice = price;
```

`newLong` is `2**62-1`. The entry price is still `1e18`. The next commit sets the price to `2e18`, and pnl is the full magnitude.

## Root cause

Equality with the pending close is treated as permission to liquidate, and nothing after that compares the new long with the old one. Collateral and position-size checks are skipped because the order is protected.

## Preconditions

- The account's pending negative equals its latest magnitude. Here both are 10, so the close is fully pending.
- The account is not maintenance-collateralized.
- Makers have already deposited `2**62-1` units of cash.

## Attack walkthrough

1. The liquidator calls `liquidate` with `2**62-1` on the pending close.
2. The equality check returns true. The huge long is stored at price `1e18`.
3. The price is committed at `2e18`.
4. Settlement computes pnl equal to the whole maker balance and transfers it.
5. The fixed market returns false on `newLong > latestMagnitude`. The cash never moves.

## Diagrams

```mermaid
flowchart TD
    A["Pending close equals the latest magnitude of 10"] --> B["Protection returns true"]
    B --> C["VULN stores long 2**62-1 at the old price"]
    C --> D["Price doubles"]
    D --> E["PnL equals the maker deposit"]
    E --> F["Maker cash is paid to the liquidated account"]
```

## Fix

**Reject a protected liquidation order that increases the position.** This is the fix
Equilibria shipped ([perennial-v2 PR 554](https://github.com/equilibria-xyz/perennial-v2/pull/554)):
a protected order with an increasing component now reverts with `MarketInvalidProtectionError`.
In the PoC's `Market` the order's increasing part is `newLong` above the position left after the
pending close, so `liquidate` gets one check in place of the VULN comment line. The storage layout,
the interface and every other line are unchanged.

```diff
         if (!_validateProtection(context)) return false;
         if (L.maintained) return false;
-        // @> VULN: pending.negative == latest magnitude passed the check, so the liquidation stores a larger long
+        if (newLong > L.latestMagnitude - L.pendingNegative) revert("MarketInvalidProtectionError"); // FIX: the order is increasing position
         L.latestMagnitude = newLong;
         L.pendingNegative = 0;
         L.entryPrice = price;
```

**Why it stops the exploit.** The attack needs the liquidation to store a long of `2**62-1` at
the old price. The pending close already takes the account from 10 to 0, so the patched
`liquidate` allows at most 0 and reverts on `2**62-1`. `run()` reverts as a whole: no long is
stored, no price is committed, and the market keeps all `2**62-1` of maker cash. An honest
liquidation of the pending close (`newLong = 0`) still succeeds.

**Provenance.** panprog's recommendation was to require the liquidation order to only decrease
the position. PR 554 does this in `InvariantLib` by adding `!newOrder.pos().eq(UFixed6Lib.ZERO)`
("the order is increasing position") to the conditions that revert a protected order. The model
has no order struct, so the patch computes the increase from `newLong` and the post-close
position. The PoC's own `MarketFixed` control uses the looser `newLong > latestMagnitude`; the
patch follows the shipped fix, which also rejects re-opening the old size of 10.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr.sol](patch/src/test/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr.sol);
[test/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr_patch.sol](test/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_liquidation_sets_max_long_and_drains_makers` (control, original code) | PASS: long of `2**62-1` stored, `2**62-1` of maker cash paid out, market empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MarketInvalidProtectionError`; market keeps `2**62-1`, account gets 0, position stays 10 |
| `test_patched_liquidationOfPendingCloseStillWorks` (functionality) | PASS: liquidation with `newLong = 0` accepted, position 0, settle after a 2x price pays 0 |
| `test_patched_otherProtectionRulesUnchanged` (functionality) | PASS: maintained and not-closing accounts still return false; re-opening to 10 reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed market. "Go to the fix" stops on the new check in `liquidate`, which
reverts before the huge long is written.
