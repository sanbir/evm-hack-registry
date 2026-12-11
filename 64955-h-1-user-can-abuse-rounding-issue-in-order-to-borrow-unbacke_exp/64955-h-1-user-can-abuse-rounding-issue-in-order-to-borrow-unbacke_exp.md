# Monolith — free-debt rounding allows unbacked borrow

> **Vulnerability classes:** precision-loss · direct-drain · integer-bounds

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke_exp.sol](test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke.md -->
<!-- date: 2025-12 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/lending` · `sector/stable` · `platform/sherlock` · `has/github` · `has/poc` · `severity/high` · `impact/loss-of-funds/direct-drain` · genome: `precision-loss` · `direct-drain` · `integer-bounds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — unbacked stablecoin mint; drain of free-debt / protocol funds |
| **Protocol** | [Monolith Stablecoin Factory](https://github.com/sherlock-audit/2025-12-monolith-stablecoin-factory) |
| **Vulnerable code** | `Lender.increaseDebt` free-debt branch — 1:1 mint when `totalFreeDebt == 0` |
| **Bug class** | Rounding / residual free-debt shares |
| **Finding** | Sherlock 2025-12-monolith · #64955 · H-1 · multi-reporter |
| **Report** | [Sherlock judging](https://github.com/sherlock-audit/2025-12-monolith-stablecoin-factory-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke.md) |
| **Status** | Local synthetic PoC (fix noted as non-trivial in report) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Free-debt share math rounds personal debt **up**.
2. Redeem + debase loops inflate `freeShares / freeDebt`; residual shares can survive after the last free-debt wei is repaid.
3. With `totalFreeDebt == 0` and residual shares still on the pool, the next borrow mints shares **1:1**.
4. New coins are issued against a share pool that still has ~1e32 leftover shares → personal debt ≪ coins received.
5. HARM: unbacked mint (e.g. 1e27 coins for ~1e22 debt).

---

## The vulnerable code

```solidity
uint256 shares = totalFreeDebt == 0 ? amount : amount.mulDivUp(totalFreeDebtShares, totalFreeDebt); // @> VULN
```

**Fix:** refuse (or reset) free-debt share minting when residual free shares remain with zero free debt; keep personal/global debt rounding consistent under redeem.

---

## Root cause

`increaseDebt` treats an empty free-debt pool as a fresh 1:1 market even when `totalFreeDebtShares > 0`. Residual shares from round-up + redeem-all-but-1 make that pool non-empty in share terms while empty in debt terms, so new borrowers receive full coin mint with a diluted liability.

---

## Preconditions

- Free-debt / redeemable path enabled for attacker-controlled accounts.
- Ability to run redeem loops (or otherwise leave residual free shares with zero free debt).

---

## Attack walkthrough

1. Inflate free-share ratio via borrow + redeem-all-but-1 (and debasement when ratio > 1e9).
2. Use a second wallet so the last free-debt wei can be repaid while residual shares remain.
3. Borrow a large amount while `totalFreeDebt == 0` → 1:1 share mint.
4. `getDebtOf` against the residual share pool is orders of magnitude below coins received.

---

## Diagrams

```mermaid
flowchart LR
    LOOP["redeem all-but-1 loops"] --> RES["residual freeShares, freeDebt=0"]
    RES --> MINT["increaseDebt 1:1 mint"]
    MINT --> UNB["coins >> personal debt"]
    UNB --> DRAIN["unbacked stablecoin"]
```

---

## Impact

Attacker mints unbacked stablecoin and can drain protocol free-debt / collateral backing. Finding logs show ~1e27 borrowed against ~1e22 debt.

---

## Fix

**Price a free-debt pool with residual shares as if it held 1 wei of debt.** When
`totalFreeDebt == 0` but `totalFreeDebtShares > 0`, `increaseDebt` now mints
`amount * totalFreeDebtShares` shares instead of `amount`. An empty pool still mints 1:1 and a
pool with debt still uses the old formula. Only this branch changes; the storage layout and the
interface are unchanged. This is the fix Monolith merged for this finding
([PR #34](https://github.com/MonolithMarket/Monolith/pull/34), "fix: Attacker can borrow coins
without backing").

```diff
     function increaseDebt(address account, uint256 amount) internal {
         if (isRedeemable[account]) {
             // Handle free debt
-            // FIX: if (totalFreeDebt == 0 && totalFreeDebtShares > 0) revert or reset shares
-            uint256 shares = totalFreeDebt == 0 ? amount : amount.mulDivUp(totalFreeDebtShares, totalFreeDebt); // @> VULN: 1:1 mint when residual freeShares leave totalFreeDebt==0
+            uint256 shares;
+            if (totalFreeDebt == 0) {
+                if (totalFreeDebtShares == 0) {
+                    shares = amount;
+                } else {
+                    // FIX: residual shares with zero debt: price the pool as if it held 1 wei of debt, so the
+                    // new borrower gets almost all shares and the new debt is not spread over the residual holders
+                    shares = amount.mulDivUp(totalFreeDebtShares, 1);
+                }
+            } else {
+                shares = amount.mulDivUp(totalFreeDebtShares, totalFreeDebt);
+            }
             freeDebtShares[account] += shares;
             totalFreeDebtShares += shares;
             totalFreeDebt += amount;
```

**Why it stops the exploit.** The attack needs the 1e27 borrow to be minted 1:1 into a pool that
still holds 1e32 residual shares, so the borrower ends up with ~0.001% of the shares and owes about
9.9999e21 for 1e27 coins. With the fix the borrower gets 1e27 * 1e32 = 1e59 shares, all but a
~1e-27 sliver of the pool, and owes the full 1e27; the residual holders carry at most 1 wei of the
new debt. In the PoC's run the exploit's next step, `getDebtOf(USER2)`, has to multiply 1e59
shares by 1e27 of debt, which does not fit in `uint256`: it panics with `0x11` and the whole run is
rolled back, so USER2 keeps 0 mUSD and no free debt is booked. Monolith's `increaseDebt` checks the
borrower's debt right after minting the shares with the same multiplication (solmate's
`mulDivUp`, which reverts on overflow), so a borrow of this size reverts there as well. Smaller
borrows go through and are charged in full (the residual-pool test below).

**Provenance.** The Sherlock report gives no mitigation ("fix is non-trivial"), and the write-up's
"refuse (or reset)" note above is not what Monolith did. PR #34 (merged 2026-02-25, commit
`952e3c5`) changes exactly this branch of `Lender.increaseDebt`; the patch applies it verbatim, so
the rest of the file moves down by 10 lines. Monolith's current `main` does not carry PR #34: its
history was replaced by the Sherlock fix branch (PRs #37, #38, #42), which keeps the old share
formula but rewrites `redeem()` to work on one borrower at a time (`redeem(borrower, ...)` burns
that borrower's shares through `decreaseDebt`), removing the pool-wide redeem and debasement the
attack uses to reach zero debt with residual shares. That redesign is far larger than this
reduction, which has no redeem path. One limit of the reduction: its `_maybeDebase()` runs on
every borrow and rescales only `totalFreeDebtShares`, not the per-account shares (the real Lender
debases only in `redeem()` and rescales each borrower lazily). It is never reached in the
vulnerable run; after the fix it fires in the attack run before the revert, so the patch tests
check the fixed share math in pools where it does not fire.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke.sol](patch/src/test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke.sol);
[test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke_patch.sol](test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 1e27 mUSD minted to USER2 against ~9.9999e21 of debt |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; USER2 holds 0 mUSD and 0 shares, `totalFreeDebt` stays 0 |
| `test_patched_residualPoolBorrowCarriesFullDebt` (functionality) | PASS: 1e9 residual shares, zero debt: a 1e27 borrow gets 1e36 shares and owes exactly 1e27; the residual holder picks up 1 wei |
| `test_patched_freeDebtBorrowStillWorks` (functionality) | PASS: fresh pool: first borrower 1e22 shares 1:1, second borrows 3e22 and owes 3e22; total debt and shares 4e22 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Lender. "Go to the fix" stops on the residual-shares branch that now
mints 1e59 shares instead of 1e27.

---

## Sources

- [AuditVault finding #64955](https://github.com/Auditware/AuditVault/blob/main/findings/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke.md)
- [Sherlock 2025-12-monolith judging](https://github.com/sherlock-audit/2025-12-monolith-stablecoin-factory-judging/issues/734)
- Vulnerable tree: [Monolith Lender.sol](https://github.com/sherlock-audit/2025-12-monolith-stablecoin-factory/blob/main/Monolith/src/Lender.sol)
