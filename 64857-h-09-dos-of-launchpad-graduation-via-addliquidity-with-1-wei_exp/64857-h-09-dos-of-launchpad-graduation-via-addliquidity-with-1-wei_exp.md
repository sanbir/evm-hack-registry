# GTE — DOS graduation via 1-wei donation + sync

> **Vulnerability classes:** frontrun · dos-resistance · frozen-funds

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei_exp.sol](test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei.md -->
<!-- date: 2025-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · genome: `frontrun` · `dos-resistance` · `frozen-funds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — temporary DOS of token graduation |
| **Protocol** | [GTE](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Vulnerable code** | `_graduate` → router `addLiquidity` → `quote` |
| **Bug class** | One-sided reserves break quote |
| **Finding** | Code4rena 2025-08 GTE · #64857 · H-09 · levantequarini |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Donate 1 wei quote to empty pair and `sync()`.
2. Reserves become one-sided `(0, >0)`.
3. `UniswapV2Library.quote` requires both reserves &gt; 0 → reverts.
4. HARM: graduation DOS.

---

## The vulnerable code

```solidity
require(reserveA > 0 && reserveB > 0, "UniswapV2Library: INSUFFICIENT_LIQUIDITY"); // @> VULN path
```

**Fix:** if either reserve is 0, bypass router and `pair.mint()` directly.

---

## Root cause

Graduation assumes empty pair (first mint) but attacker can create one-sided reserves first.

---

## Preconditions

- Target pair exists (or is creatable) before graduation liquidity is added.
- Attacker can transfer 1 wei + call sync.

---

## Attack walkthrough

1. Transfer 1 wei quote to pair; `sync()`.
2. Call graduation / addLiquidity path.
3. `quote` reverts → graduation fails.

---

## Diagrams

```mermaid
sequenceDiagram
  participant Atk as Attacker
  participant Pair as UniV2Pair
  participant LP as Launchpad
  Atk->>Pair: transfer 1 wei quote
  Atk->>Pair: sync one-sided reserves
  LP->>Pair: graduate addLiquidity quote
  Pair-->>LP: revert INSUFFICIENT_LIQUIDITY
```

---

## Impact

Denial of launchpad graduation until reserves are corrected.

---

## Fix

**Bypass the router quote when the pair has an empty or one-sided reserve.** `_graduate` now
takes the router path (`addLiquidity` → `UniswapV2Library.quote`) only when both pair reserves are
greater than zero. With an empty or one-sided pair it skips the router and seeds the pair directly
(in GTE: transfer both amounts to the pair and call `pair.mint()`). One code line changes; the interface
and storage layout do not.

```diff
-        // Mirrors router.addLiquidity → quote(amountADesired, reserveA, reserveB)
-        UniswapV2Library.quote(tokensToLock, reserveA, reserveB);
+        // FIX: router.addLiquidity → quote() only if both reserves > 0; else bypass router: pair.mint() directly
+        if (reserveA > 0 && reserveB > 0) UniswapV2Library.quote(tokensToLock, reserveA, reserveB);
         graduated = true;
     }
```

**Why it stops the exploit.** The attack donates 1 wei of quote and calls `sync()`, so the pair's
reserves become (0 launch tokens, 1 wei quote). On the original code `_graduate` then calls
`quote()`, whose `require(reserveA > 0 && reserveB > 0)` reverts, and graduation fails. With the
fix the zero reserve sends graduation down the direct path, `quote()` is not called, and the token
graduates. In a real UniswapV2 pair the first `mint()` counts only `balance - reserve`, so the
donated wei does not distort the minted LP. The attack's own check `require(dosed)` then reverts with
`harm not demonstrated: graduation should DOS`.

**Provenance.** The fix follows the Code4rena H-09 recommendation
([report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad)): read
`pair.getReserves()` and, if either reserve is 0, bypass the router and mint through the pair. The
published report lists no sponsor fix commit for this finding. The PoC's reduced `Launchpad` models
the router path only by its `quote()` call (no tokens move), so the patch guards that call with the
recommended condition, and the direct-mint branch has no token movement to model either. The
condition also covers a fully empty pair (0, 0), which this reduced model would otherwise route
through `quote()` too.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei.sol](patch/src/test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei.sol);
[test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei_patch.sol](test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: reserves (0, 1 wei) after `sync()`; `graduate()` reverts, `dosed` true, not graduated |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm not demonstrated: graduation should DOS`; replaying the donation + `sync()` leaves reserves (0, 1 wei) and `graduate()` succeeds, `graduated` true |
| `test_patched_graduatesIntoEmptyPair` (functionality) | PASS: honest graduation into an empty (0, 0) pair succeeds |
| `test_patched_twoSidedReservesStillUseRouterQuote` (functionality) | PASS: with 500e18 / 250e18 reserves `quote()` still runs (a zero amount is rejected) and a valid graduation succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Launchpad`. "Go to the fix" stops on the line where the zero reserve
now skips the router quote.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/Launchpad.sol#L500
