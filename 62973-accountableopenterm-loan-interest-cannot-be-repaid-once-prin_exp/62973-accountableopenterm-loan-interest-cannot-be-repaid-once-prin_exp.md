# Accountable — `AccountableOpenTerm` interest cannot be repaid once principal hits zero

> **Vulnerability classes:** vuln/logic/debt-accounting · fee-theft · debt-accrual-update

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin_exp.sol](test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/lending` · `sector/stable` · `platform/cyfrin` · `decimal-mismatch` · `fee-theft` · `debt-accrual-update` · `fee-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — accrued interest permanently forgiven; LPs receive principal only |
| **Protocol** | Accountable — `AccountableOpenTerm` |
| **Vulnerable code** | `repay()` marks `loanState = Repaid` when `outstandingPrincipal` hits zero without collecting scale-factor interest |
| **Bug class** | Principal-first debt model leaves virtual interest unpayable after Repaid |
| **Finding** | Cyfrin 2025-10-16 Accountable v2.0 · #62973 · reporter **Immeas** |
| **Report** | [Cyfrin Accountable v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-16-cyfrin-accountable-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin.md) |
| **Status** | Audit finding — fixed (debt shares). Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Interest accrues virtually via `_scaleFactor` / `scaleFactor`.
2. `repay()` only reduces `outstandingPrincipal`; excess for interest is optional.
3. When principal reaches zero the loan flips to `Repaid`.
4. In `Repaid`, `_requireLoanOngoing()` blocks further `supply`/`repay`, and `sharePrice` falls back to `assetShareRatio` (ignores scale factor).
5. All accrued interest is permanently unpayable — LPs get 0 yield.

---

## The vulnerable code

```solidity
if (assets >= outstandingPrincipal) {
    outstandingPrincipal = 0;
    loanState = LoanState.Repaid; // @> VULN: principal-zero → Repaid without requiring interest
    // FIX: burn debt shares at current scaleFactor; Repaid only when debtShares == 0
}
```

---

## Root cause

Liability is tracked as principal with a separate virtual scale factor, but the only funding paths reduce principal first. Hitting principal zero is treated as full repayment even when scale factor implies unpaid interest.

## Preconditions

- Open-term loan with positive interest rate; principal outstanding.
- Time passes so `scaleFactor > PRECISION`.
- Borrower repays exactly principal (maliciously or accidentally).

## Attack walkthrough

1. LP deposits `USDC_AMOUNT`; borrower draws full principal.
2. Accrue ~180 days of interest → `scaleFactor > 1e36`.
3. Borrower repays exactly principal → `loanState = Repaid`.
4. `sharePrice` returns 1:1 `assetShareRatio` (no interest realized).
5. Further `supply(1)` reverts via `_requireLoanOngoing()`.

## Diagrams

```mermaid
sequenceDiagram
    participant LP
    participant Vault
    participant Loan
    participant Borrower
    LP->>Vault: deposit principal
    Borrower->>Loan: borrow full principal
    Note over Loan: scaleFactor grows with time
    Borrower->>Loan: repay principal only
    Loan->>Loan: principal=0 → Repaid
    Note over Loan: interest unpayable
    Borrower--xLoan: supply interest blocked
    Note over LP: redeem at 1:1 zero yield
```

## Impact

LPs systematically underpaid; a borrower can always avoid interest by repaying principal before realizing it. Unintentional last payments that exhaust principal have the same effect.

## Fix

**Track the borrower's debt in shares and close the loan only when no shares are left.**
`outstandingPrincipal` now holds debt shares: `borrow()` mints `assets * PRECISION / scaleFactor`
(rounded up), `repay()` caps the payment at the debt, burns `assets * PRECISION / scaleFactor`
shares (rounded down), and sets `Repaid` only when no shares are left. The variable keeps its name
and slot, the external interface is unchanged, and `supply()` / `sharePrice()` are untouched. This
is the accounting Accountable shipped (fix commits `fce6961` / `8e53eba`, verified by Cyfrin).

```diff
     function borrow(uint256 assets) external {
         _requireLoanOngoing();
         require(msg.sender == borrower, "borrower");
-        outstandingPrincipal += assets;
+        outstandingPrincipal += (assets * PRECISION + scaleFactor - 1) / scaleFactor; // FIX: mint debt shares (rounded up)
         vault.pull(borrower, assets);
     }
 
-    /// @notice Repay assets. First reduces outstandingPrincipal; when principal
-    /// hits zero the loan is marked Repaid — accrued interest is never required.
+    /// @notice Repay assets. Burns debt shares at the current scaleFactor; the
+    /// loan is Repaid only once every share (principal + interest) is burned.
     function repay(uint256 assets) external {
         _requireLoanOngoing();
         require(msg.sender == borrower, "borrower");
+        // FIX: the debt is the debt shares valued at the current scaleFactor (rounded up)
+        uint256 debt = (outstandingPrincipal * scaleFactor + PRECISION - 1) / PRECISION;
+        if (assets > debt) assets = debt;
         asset.transferFrom(msg.sender, address(vault), assets);
         vault.push(assets);
 
-        if (assets >= outstandingPrincipal) {
-            // FIX: track debt shares; only mark Repaid when debtShares == 0 after burning at current scaleFactor
-            outstandingPrincipal = 0;
-            loanState = LoanState.Repaid; // @> VULN: principal hits zero → loan marked Repaid WITHOUT requiring interest (scaleFactor) to be paid
-        } else {
-            outstandingPrincipal -= assets;
+        outstandingPrincipal -= (assets * PRECISION) / scaleFactor; // FIX: burn debt shares at the current scaleFactor, not 1:1
+        if (outstandingPrincipal == 0) {
+            loanState = LoanState.Repaid; // FIX: Repaid only once no debt (principal + interest) is left
         }
     }
```

**Why it stops the exploit.** The attack relies on a principal-sized payment zeroing the debt.
With the fix, the 1,000,000 USDC borrow mints 1,000,000 USDC worth of shares at `scaleFactor` 1.0.
After 180 days `scaleFactor` is about 1.075, so the same shares are worth 1,075,000 USDC. Repaying
exactly 1,000,000 USDC burns only 930,232.558139 shares; 69,767.441861 shares (75,000 USDC of
interest) are left, the loan stays `Ongoing`, and the run's `require(... Repaid, "flipped to Repaid")`
reverts, rolling the whole run back. Replaying the same steps by hand, a second `repay` of the
remaining 75,000.000001 USDC closes the loan and the vault ends with 1,075,000.000001 USDC: the
LPs get their interest. Rounding (shares minted up, burned down) favours the LPs by at most a
couple of USDC base units.

**Provenance.** Cyfrin recommended modelling the borrower's liability in debt shares; Accountable
fixed it in commits `fce6961` and `8e53eba` of its private `credit-vaults-internal` repo. Those
commits are not public, so the patch follows the shipped code as verified on Monad
([AccountableOpenTerm implementation](https://monadscan.com/address/0x59B0b84371BB3261FAD538C512eFFFc414CC1725#code)):
`borrow()` adds `maxBorrowable.mulDiv(PRECISION, _scaleFactor, Ceil)` to `_loan.outstandingPrincipal`
("tracked in debt share units"), `repay()` caps the payment at
`outstandingPrincipal.mulDiv(_scaleFactor, PRECISION, Ceil)`, burns
`repaymentPrincipal.mulDiv(PRECISION, scaleFactor_, Floor)` and sets `Repaid` only when
`outstandingPrincipal == 0`. The PoC's reduced contract has no fee manager, withdrawal queue or
time-based accrual, so only the debt-share accounting is carried over.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin.sol](patch/src/test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin.sol);
[test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin_patch.sol](test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_principalOnlyRepayForgivesInterest` (control, original code) | PASS: 74,999.999999 USDC of interest accrued, loan `Repaid` after a 1,000,000 USDC repayment, share price 1:1, `supply` blocked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `flipped to Repaid`; by hand, 75,000.000001 USDC is still owed after the principal-only repayment, paying it closes the loan and the vault holds 1,075,000.000001 USDC |
| `test_patched_partialAndFullRepayPayInterest` (functionality) | PASS: debt 1,075,000 USDC; a 400,000 USDC partial repayment keeps the loan open; an overpayment pulls only the remaining debt and closes it at a ~1.075 share price |
| `test_patched_noInterestRepayCloses` (functionality) | PASS: with no interest accrued, repaying the principal closes the loan at 1:1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed loan. "Go to the fix" stops on the repayment that now burns only part
of the debt shares.

## Sources

- [AuditVault finding #62973](https://github.com/Auditware/AuditVault/blob/main/findings/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin.md)
- [Cyfrin Accountable v2.0 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-16-cyfrin-accountable-v2.0.md)
- Reduced source: Accountable-Protocol `AccountableOpenTerm` — `repay` / `_requireLoanOngoing` / `sharePrice` (fixed in `fce6961`, `8e53eba`)
