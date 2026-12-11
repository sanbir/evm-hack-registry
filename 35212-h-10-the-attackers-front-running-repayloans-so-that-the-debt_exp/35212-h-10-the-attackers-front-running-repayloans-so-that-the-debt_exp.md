# Gondi — front-running repayLoan via loanId rotation

> **Vulnerability classes:** vuln/frontrun · vuln/liquidation-logic · vuln/dos

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.sol](test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `mergeTranches` / `addNewTranche` / refinance rotate `loanId` and delete the old entry; a lender can front-run `repayLoan` so the borrower cannot repay, then liquidate and seize the NFT |
| **Protocol** | [Gondi](https://www.gondi.xyz) — multi-source NFT lending |
| **Vulnerable code** | `repayLoan` → `_baseLoanChecks` after id-changing `mergeTranches` |
| **Bug class** | Loan-id invalidation / MEV front-run DoS on repayment |
| **Finding** | Code4rena — Gondi, 2024-04 · #35212 · reporter **zhaojie** |
| **Report** | [code4rena.com/reports/2024-04-gondi](https://code4rena.com/reports/2024-04-gondi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.md) |
| **Status** | Audit finding — confirmed high (lender motivation); mitigated by limiting id-changing call paths |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `repayLoan` requires `_loan.hash() == _loans[loanId]`.
2. `mergeTranches` writes a **new** loanId and `delete _loans[old]`.
3. Front-running a repay with merge makes the old id invalid → repay reverts.
4. Near expiry the lender forces liquidation; with a single merged tranche the NFT is claimed directly.

## The vulnerable code

```solidity
function repayLoan(...) external {
    // ...
    _baseLoanChecks(loanId, loan); // @> VULN if loanId was rotated
}

function mergeTranches(...) external {
    _loans[loanId] = loanMergedTranches.hash();
    delete _loans[_loanId]; // invalidates in-flight repay with old id
}
// FIX: do not delete old id / block id-changing calls near expiry / restrict caller
```

## Root cause

Loan identity is a mutable mapping key. Any function that rotates the key without borrower consent can race a repay (or refinance/liquidate) mempool transaction. A hostile lender is highly motivated near expiry: block repayment, then foreclose the NFT.

## Attack walkthrough

1. Borrower has a 2-tranche loan; NFT escrowed; repay would succeed.
2. Attacker/lender calls `mergeTranches` (permissionless in the audited code) collapsing to one tranche and a new loanId.
3. Borrower's `repayLoan(oldId, …)` fails `InvalidLoanError`.
4. Liquidation on the new single-tranche loan claims the NFT to the remaining lender.

## Diagrams

```mermaid
sequenceDiagram
  participant B as Borrower
  participant Mem as Mempool
  participant L as LenderAttacker
  participant MSL as MultiSourceLoan
  B->>Mem: repayLoan oldId
  L->>MSL: mergeTranches front-run
  MSL->>MSL: newId written, oldId deleted
  Mem->>MSL: repayLoan oldId
  MSL-->>B: revert InvalidLoanError
  L->>MSL: liquidateLoan newId
  MSL->>L: NFT transferred
```

## Impact

Borrowers can be prevented from repaying near expiry and lose NFT collateral. Severity raised to high once lender motivation was recognized. Mitigation limited who can rotate loan identity and under what conditions.

## Fix

**Let only the tranche lender merge tranches, and only its own.** `mergeTranches()` now reverts
with `InvalidCallerError` unless `msg.sender` is the lender of the merged tranches, and with
`MismatchError` if the range includes another lender's tranche. Nothing else changes: same
storage layout, same function signatures, `repayLoan` / `liquidateLoan` untouched. The caller
check is the one Gondi shipped for `mergeTranches`
([mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/50)).

```diff
     error RepayFailed();
+    error InvalidCallerError(); // FIX: caller of mergeTranches is not the tranche lender
+    error MismatchError(); // FIX: merged tranches belong to different lenders
 
-    /// @notice Permissionless tranche merge — rotates loanId (production shape).
+    /// @notice Tranche merge — rotates loanId. FIX: only the lender of the merged tranches.
     function mergeTranches(uint256 _loanId, Loan memory _loan, uint256 _minTranche, uint256 _maxTranche)
         external
         returns (uint256 newLoanId, Loan memory merged)
     {
         _baseLoanChecks(_loanId, _loan);
         require(_maxTranche < _loan.tranche.length && _minTranche <= _maxTranche, "range");
+        // FIX (Gondi): only the tranche lender may merge, so nobody else can rotate the loanId.
+        if (msg.sender != _loan.tranche[_minTranche].lender) revert InvalidCallerError();
 
         newLoanId = _nextLoanId++;
         // Merge range into a single tranche (sum principals).
         uint256 sumPrincipal;
         address keepLender = _loan.tranche[_minTranche].lender;
         for (uint256 i = _minTranche; i <= _maxTranche; i++) {
+            if (_loan.tranche[i].lender != keepLender) revert MismatchError(); // FIX: own tranches only
             sumPrincipal += _loan.tranche[i].principalAmount;
         }
         ...
         _loans[newLoanId] = loanHash(merged);
-        // FIX: do not delete old loanId (or block id-changing calls near expiry).
-        // @> VULN: deletes old loanId — front-run invalidates in-flight repayLoan
+        // The old id is still retired, but only the lender of the merged tranches
+        // can get here (checked above): a third party cannot front-run repayLoan.
         delete _loans[_loanId];
     }
```

**Why it stops the exploit.** The attack needs `mergeTranches(oldId, L, 0, 1)` to write a new
loanId and delete the one the borrower's `repayLoan` carries. In the patched run the caller is
the Exploit contract, not lender A (`0xA1`), so the call reverts with `InvalidCallerError`
before any id is written. The revert unwinds `run()`: the loanId never rotates, no repay is
blocked, there is no single-tranche loan to liquidate, and the NFT stays with the borrower
(not lender A). The same-lender check closes the other half of the reduced attack: even lender A
itself cannot fold lender B's 40e18 tranche into its own to get a one-tranche loan it can claim.

**Provenance.** Gondi did not ship a dedicated H-10 PR. It mitigated the finding by restricting
the calls that rotate the loanId: `mergeTranches` became lender-only (branch `fix/69`, diff quoted
in [mitigation issue 50](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/50)),
`addNewTranche` became borrower-only (H-12), and lender-initiated refinances lock the loan. The
mitigation review marked H-10 as mitigated on that basis
([issue 121](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/121)). This
reduced contract only has `mergeTranches`, so the patch adds the shipped caller check there. The
reduction had also dropped production's same-lender check from `_mergeTranches` (production
reverts with `MismatchError` when the merged tranches have different lenders or start times);
without it the tranche lender could still merge another lender's tranche into its own, so the
patch restores the lender part of it. The warden's recommendation ("do not delete `_loanId`") was not
adopted: it would leave two live loan ids for one escrowed NFT. The judge suggested blocking
id-changing calls near expiry instead. A residual case remains, and Gondi and the mitigation
reviewer accepted it: a lender that holds two of its own tranches can still merge them once,
just before a last-minute repay.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.sol](patch/src/test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.sol);
[test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt_patch.sol](test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_mergeTranches_frontrun_blocks_repay_and_seizes_nft` (control, original code) | PASS: repay with the old id fails after the merge; the NFT ends with lender A (100e18 loan) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidCallerError`; NFT stays with the borrower, no loan id written |
| `test_patched_frontrunBlockedRepaySucceeds` (2-lender loan) | PASS: a stranger's merge reverts (`InvalidCallerError`), lender A's merge of B's tranche reverts (`MismatchError`); the repay with the original id pays A 60e18 and B 40e18 and returns the NFT |
| `test_patched_lenderMergesOwnTranches` (merging still works) | PASS: lender A merges its two tranches into one 100e18 tranche under a new id; the borrower repays it and gets the NFT back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the caller check in
`mergeTranches` that now reverts.

## Taxonomy

- genome: liquidation-logic, frontrun, use-reentrancy-guard, dos-resistance, frontrun-exposure, liquidation-underwater, reentrancy-guard, timestamp-dependence
- sector: lending, nft, nft-lending
- severity: high
- platform: code4rena
- impact: mev/frontrun

## Sources

- [AuditVault finding #35212](https://github.com/Auditware/AuditVault/blob/main/findings/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.md)
- [Code4rena report 2024-04-gondi](https://code4rena.com/reports/2024-04-gondi)
- Reduced from [code-423n4/2024-04-gondi@b9863d7](https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/loans/MultiSourceLoan.sol) `mergeTranches` / `repayLoan` / `_baseLoanChecks`
