# Rubicon — Precision loss makes openPosition leverage higher than expected

> **Vulnerability classes:** precision-loss · integer-bounds · liquidation-underwater

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the_exp.sol](test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — leverage=1e18+1 floors desired to initMargin; lastBorrow=0 triggers 100% CF borrow (~1.7x) |
| **Protocol** | [Rubicon](https://rubicon.finance) |
| **Bug class** | precision-loss · integer-bounds · liquidation-underwater |
| **Finding** | Code4rena 2023-04-rubicon · #48955 · H-16 · reporter **cccz** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.md) |
| **Status** | Confirmed. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

wmul floor makes desired==init; lastBorrow=0 is treated as full borrow instead of zero extra leverage.

---

## The vulnerable code

See synthetic `test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.sol` (`@> VULN` markers).

**Fix:** Treat lastBorrow==0 with no excess as zero borrow; tighten leverage precision.

---

## Root cause

wmul floor makes desired==init; lastBorrow=0 is treated as full borrow instead of zero extra leverage.

---

## Preconditions

Protocol deployed with the vulnerable code paths from the Code4rena contest.

---

## Attack walkthrough

See PoC `run()` and [output.txt](output.txt).

---

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Protocol
    User->>Protocol: trigger vulnerable path
    Protocol->>Protocol: hit @> VULN line
    Protocol-->>User: harm realized
```

---

## Impact

leverage=1e18+1 floors desired to initMargin; lastBorrow=0 triggers 100% CF borrow (~1.7x)

---

## Fix

**Round the desired position size up in `_borrowLimit`.** `desiredAmount` is computed with a
ceiling division instead of the flooring `wmul`, a one-line change in place. Nothing else
changes: `openPosition`, the `lastBorrow == 0` meaning "borrow 100%", the storage layout and the
interface are as before.

```diff
         pure
         returns (uint256 limit, uint256 lastBorrowOut)
     {
-        uint256 desiredAmount = wmul(assetAmount, leverage); // FLOOR
+        uint256 desiredAmount = (assetAmount * leverage + WAD - 1) / WAD; // FIX: round up, so leverage > 1x never floors to initMargin
         uint256 _assetAmount = assetAmount;
         uint256 loopBorrowed;
         uint256 _limit;
```

**Why it stops the exploit.** The bug needs `desiredAmount` to equal `initMargin` although the
requested leverage is above 1x. With the ceiling, `desiredAmount` = 4e8 + 1 for a 4e8 margin at
leverage 1e18+1, so the first loop's overshoot leaves `borrowDelta` = 1 and `lastBorrow` =
1e18 / 2.8e8 = 3571428571 instead of 0. `openPosition` then takes the partial-borrow branch,
`wmul(2.8e8, 3571428571)` = 0, so nothing is borrowed and the position stays at 1x
(`actualLeverage` = 1e18) instead of 1.7x. The PoC's `require(position.lastBorrow() == 0)`
fails, so `run()` reverts with `lastBorrow should be 0`; the pool keeps its 10e18 and no debt is
booked.

**Provenance.** The finding's Recommended Mitigation offers two options: round up when
calculating `_desiredAmount` in `_borrowLimit`, or stop borrowing when `_lastBorrow` = 0. The
patch uses the first. Rubicon confirmed the issue and said `leverage` should be made less
precise ([findings issue #281](https://github.com/code-423n4/2023-04-rubicon-findings/issues/281)),
but published no fix: `contracts/utilities/poolsUtility/Position.sol` in
[RubiconDeFi/rubi-protocol-v2](https://github.com/RubiconDeFi/rubi-protocol-v2) has no commit
after the contest. The one-line "**Fix:**" note under The vulnerable code describes the second
option; the verified patch is the rounding change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.sol](patch/src/test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.sol);
[test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the_patch.sol](test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_precisionLossLeverage` (control, original code) | PASS: `lastBorrow` 0, 2.8e8 borrowed, `actualLeverage` 1.7e18 for a 1e18+1 request |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `lastBorrow should be 0`; the same `openPosition` call gives `lastBorrow` 3571428571, 0 borrowed, `actualLeverage` 1e18 |
| `test_patched_leveragedOpenStillWorks` (functionality) | PASS: 1.5x on a 1e18 margin borrows 499999999999999999, `actualLeverage` 1499999999999999999 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the rounded-up `desiredAmount`.

---

## Taxonomy

- `genome: precision-loss · integer-bounds · liquidation-underwater`
- `severity/high` · `platform/code4rena`

---

## Sources

- [AuditVault finding #48955](https://github.com/Auditware/AuditVault/blob/main/findings/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · contracts/utilities/poolsUtility/Position.sol _borrowLimit / openPosition
