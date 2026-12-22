# Licredity — decreaseDebtShare bypasses interest accrual

> **Vulnerability classes:** vuln/accounting/missing-accrual · impact/yield-theft · trigger/direct-call

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin_exp.sol](test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — borrowers can repay via direct `decreaseDebtShare` using a stale debt ratio, skipping accrued interest and reducing LP/protocol yield |
| **Protocol** | [Licredity](https://licredity.com) v1/v2 — debt share accounting |
| **Vulnerable code** | `Licredity::decreaseDebtShare` — missing `_collectInterest()` before reading `totalDebtBalance/totalDebtShare` |
| **Bug class** | Missing pull-accrual on a “safe” path |
| **Finding** | Cyfrin — Licredity v2.0, 2025-09 · #62350 · reporter **Immeas** |
| **Report** | [2025-09-01-cyfrin-licredity-v2.0.md](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin.md) |
| **Status** | Audit finding — fixed in PR#59. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Interest accrues only in `unlock` / swap / LP add-remove paths.
2. `decreaseDebtShare` is allowed outside `unlock` because it only reduces debt.
3. It burns `fullMulDivUp(delta, totalDebtBalance, totalDebtShare)` **without** accruing first.
4. After time/pending interest is due, a direct repay costs **principal only**.
5. **HARM:** `amountRepaid == amountBorrowed` while the accrued preview is strictly higher.

---

## The vulnerable code

```solidity
function decreaseDebtShare(uint256 positionId, uint256 delta, bool useBalance)
    external
    returns (uint256 amount)
{
    // FIX: _collectInterest();
    uint256 _totalDebtShare = totalDebtShare; // @> VULN: stale ratio
    uint256 _totalDebtBalance = totalDebtBalance;
    amount = _fullMulDivUp(delta, _totalDebtBalance, _totalDebtShare);
    // ... burn amount, decrease shares ...
}
```

---

## Root cause

“Repay-only” was treated as safe and skipped the accrual gate that every other state-changing path hits. The share→balance conversion then uses a stale index.

## Preconditions

- Outstanding debt shares exist.
- Interest is pending (time elapsed / accrual not yet pulled).
- Borrower calls `decreaseDebtShare` directly (not via `unlock`).

## Attack walkthrough

1. Open position, borrow `DELTA` shares → receive principal debt fungible.
2. Interest becomes pending (in the real system: time passes; in the synthetic: a one-shot pending accrual flag).
3. Preview with accrual > principal.
4. Direct `decreaseDebtShare` repays at the stale ratio → principal only.
5. Interest share never paid.

## Diagrams

```mermaid
sequenceDiagram
  participant B as Borrower
  participant L as Licredity
  B->>L: increaseDebtShare
  Note over L: interest pending, not yet pulled
  B->>L: decreaseDebtShare direct
  Note over L: reads stale totalDebtBalance
  L-->>B: burn principal only
  Note over B,L: interest skipped vs unlock path
```

## Impact

- Lower realized interest for LPs and protocol revenue.
- Distorted debt accounting until some other action accrues.
- Even unintentional early repayments reduce net APY.

## Fix

**Accrue interest at the start of decreaseDebtShare.** `decreaseDebtShare()` now calls
`_collectInterest()` before it reads `totalDebtShare` and `totalDebtBalance`. Nothing else
changes: the storage layout, the external interface and the repayment formula stay the same.
This is the fix Licredity shipped in [PR#59](https://github.com/Licredity/licredity-v1-core/pull/59)
(commit [`8ca2a35`](https://github.com/Licredity/licredity-v1-core/commit/8ca2a35e2af1db4e0ae2f92c779df96f42d18286)).

```diff
-    /// @notice Vulnerable: NO _collectInterest() at the start
+    /// @notice Accrues pending interest before reading the debt ratio
     function decreaseDebtShare(uint256 positionId, uint256 delta, bool useBalance)
         external
         returns (uint256 amount)
     {
         Position storage position = positions[positionId];
 
-        // FIX: _collectInterest(); // pull-accrue before reading the ratio
-        uint256 _totalDebtShare = totalDebtShare; // @> VULN: missing _collectInterest() — reads stale totalDebtShare/Balance
+        _collectInterest(); // accrue interest and update total debt balance
+        uint256 _totalDebtShare = totalDebtShare; // gas saving
         uint256 _totalDebtBalance = totalDebtBalance; // gas saving
         // amount of debt fungible to be burned
         amount = _fullMulDivUp(delta, _totalDebtBalance, _totalDebtShare);
```

**Why it stops the exploit.** The attack repays its 1e14 debt shares with a direct
`decreaseDebtShare` call, outside `unlock`, so the stale ratio prices them at the 1e14
principal. With the fix the call first books the pending 10% (`totalDebtBalance` 1e14 → 1.1e14),
so the same shares cost 1.1e14 debt fungible. The borrower holds only the 1e14 it borrowed, the
burn underflows with `Panic(0x11)` and the whole repayment is rolled back: the debt stays
outstanding and no interest is skipped. Repaying after `unlock` still costs 1.1e14 (interest is
accrued once, not twice).

**Provenance.** Cyfrin recommended either accruing at the start of `decreaseDebtShare` or
allowing it only inside `unlock`. Licredity chose the first: commit `8ca2a35` adds
`_collectInterest(false);` before the two total-debt reads, and commit `81e54c0` adds a test
that a direct repay pays the accrued amount. The PoC's reduced `_collectInterest()` takes no
argument, so the patch calls it without one, on the line that held the PoC's `// FIX:` comment.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin.sol](patch/src/test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin.sol);
[test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin_patch.sol](test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_decreaseDebtShare_skipsInterest` (control, original code) | PASS: 1e14 borrowed, 1e14 repaid, while the accrued preview is 1.1e14 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; a principal-only direct repay reverts and the 1e14 shares stay outstanding |
| `test_patched_directRepayChargesInterest` (direct repay) | PASS: a direct `decreaseDebtShare` without `unlock` burns 1.1e14, equal to the accrued preview |
| `test_patched_unlockThenRepayAccruesOnce` (unlock path) | PASS: repay after `unlock` burns 1.1e14, no double accrual |
| `test_patched_partialRepayFromBalance` (`useBalance` path) | PASS: half the shares repaid for 5.5e13 at the accrued ratio |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the new `_collectInterest()`
call at the start of `decreaseDebtShare`.

## Sources

- [AuditVault finding #62350](https://github.com/Auditware/AuditVault/blob/main/findings/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin.md)
- [Cyfrin Licredity v2.0 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md)
- Vulnerable source: `Licredity/licredity-v1-core@e8ae10a` — `src/Licredity.sol` (`decreaseDebtShare`)
- Fix: [PR#59](https://github.com/Licredity/licredity-v1-core/pull/59) commits `8ca2a35`, `81e54c0`

### Taxonomy (AuditVault)

- `severity/high` · `sector/lending` · `platform/cyfrin`
- genome: stale-price · defi/price-manipulation · debt-accrual-update · timestamp-dependence
