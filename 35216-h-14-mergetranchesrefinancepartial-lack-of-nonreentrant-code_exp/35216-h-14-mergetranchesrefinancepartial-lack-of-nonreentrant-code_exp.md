# Gondi — mergeTranches reenters and double-books one NFT

> **Vulnerability classes:** vuln/reentrancy/single-function

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code.md -->
<!-- date: 2024-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Gondi |
| **Finding** | Code4rena 2024-04 H-14, AuditVault 35216 |
| **Vulnerable code** | `MultiSourceLoan.mergeTranches` |
| **Harm** | 1,000 CASH taken from a lender; the NFT is pulled back out and the lender's loan stays unpaid |
| **Chain** | local synthetic |

## TL;DR

`refinanceFromLoanExecutionData` is `nonReentrant`, but it calls the offer validator before it stores the replacement loan. `mergeTranches` does not use that lock. The validator reenters `mergeTranches` and writes a second loan for the same NFT. The attacker repays one copy, receives the NFT, borrows 1,000 CASH from a real lender against it, then repays the other copy and takes the NFT back. The victim's loan is still recorded. The victim's balance is 0.

## The vulnerable code

```solidity
function mergeTranches(uint256 _loanId, Loan memory _loan, uint256 _minTranche, uint256 _maxTranche)
    external
    returns (uint256, Loan memory)
{
    _baseLoanChecks(_loanId, _loan);
    uint256 loanId = _getAndSetNewLoanId();
    Loan memory loanMergedTranches = _mergeTranches(loanId, _loan, _minTranche, _maxTranche);
    // @> VULN: no nonReentrant. A validator callback writes a second live loan for the same NFT.
    _loans[loanId] = loanMergedTranches.hash();
    delete _loans[_loanId];
    return (loanId, loanMergedTranches);
}
```

The report adds `nonReentrant` to `mergeTranches` and to `refinancePartial`. The control does that for `mergeTranches`. The callback then reverts with `Reentered`, the refinance rolls back, and the victim still holds 1,000 CASH.

## Root cause

The refinance path takes the reentrancy lock and then makes an external call into an offer validator the caller chose. `mergeTranches` checks that the old loan hash is still stored, allocates a new id, and writes that hash. It never looks at the lock. The callback therefore deletes the original loan and inserts a sibling loan while refinance still has the NFT id in memory. When refinance resumes it writes its own loan for the same token. One escrowed NFT now backs two loans, both with the attacker as lender and a zero principal, so either repay returns the token.

## Preconditions

The attacker already has a loan on NFT 1, with themselves as lender, so repaying a copy costs nothing. The victim has approved 1,000 CASH to the loan contract. The refinance execution data points its offer validator at the attacker's contract. No admin key is required. `mergeTranches` is external.

## Attack walkthrough

1. The victim holds 1,000 CASH, approved to the loan contract. NFT 1 is escrowed on loan 1. Principal is 0. Borrower and lender are the attacker.
2. The attacker calls `refinanceFromLoanExecutionData` and passes their own contract as the validator.
3. Refinance checks loan 1, reserves the next id, and calls `validateOffer` before storing anything.
4. The validator calls `mergeTranches` on loan 1. The lock does not stop it. A new loan is stored for NFT 1 and loan 1 is deleted.
5. Refinance stores the reserved id, also pointing at NFT 1. Two live loans now share the token.
6. The attacker repays the refinance copy. Principal is 0. The NFT is transferred back.
7. The attacker borrows 1,000 CASH from the victim against that NFT. The token is escrowed again. The victim's balance goes to 0.
8. The attacker repays the merged copy. `repayLoan` sends NFT 1 to the borrower again. The victim's loan hash is still stored, and nobody repaid the 1,000 CASH.

The control puts `nonReentrant` on `mergeTranches`. The same callback reverts. The victim's 1,000 CASH never moves, and NFT 1 stays in the original escrow.

## Diagrams

```mermaid
flowchart TD
    A["NFT 1 sits in loan 1, principal 0"] --> B["Refinance calls the attacker validator before storing"]
    B --> C["VULN: mergeTranches writes a second loan for NFT 1"]
    C --> D["Refinance stores its own loan for the same NFT"]
    D --> E["Repay the first copy and the NFT comes back"]
    E --> F["Victim pays 1000 CASH to borrow against that NFT"]
    F --> G["Repay the other copy and the NFT leaves the victim loan"]
```

## Impact

The attacker holds 1,000 CASH that belonged to the victim, and holds NFT 1 as well. The victim's loan is still in storage, so the debt was not cleared and there is no collateral left to seize. The duplicate loan is what made the second withdrawal possible. Calling `mergeTranches` twice in separate transactions does not do this: the original id is deleted by the first call, and the second call cannot pass `_baseLoanChecks`.

## Remediation

Add `nonReentrant` to `mergeTranches` and `refinancePartial`, the same guard `refinanceFromLoanExecutionData` already uses. A callback during refinance must not be able to insert another loan for the escrowed NFT.

## Fix

**Make mergeTranches take the same nonReentrant lock as refinance.** `mergeTranches` gets the
contract's existing `nonReentrant` modifier, the one `refinanceFromLoanExecutionData` already
uses. This is the fix Gondi shipped for H-14 (florida-contracts PR #383, confirmed in the
[mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/92)).
The storage layout, the function's interface and every other function stay the same; only the
comment above the merge write is reworded.

```diff
     function mergeTranches(uint256 _loanId, Loan memory _loan, uint256 _minTranche, uint256 _maxTranche)
         external
         virtual
+        nonReentrant // FIX: same lock refinanceFromLoanExecutionData holds
         returns (uint256, Loan memory)
     {
         return _mergeTranchesEntry(_loanId, _loan, _minTranche, _maxTranche);
@@
         Loan memory loanMergedTranches = _mergeTranches(loanId, _loan, _minTranche, _maxTranche);
-        // @> VULN: no nonReentrant. A validator callback writes a second live loan for the same NFT.
+        // mergeTranches is nonReentrant now: a validator callback inside refinance can no longer reach this write.
         _loans[loanId] = loanMergedTranches.hash();
```

**Why it stops the exploit.** The attack needs the offer validator, called while refinance holds
the lock, to run `mergeTranches` and store a second loan for NFT 1. With the fix that call sees
`locked != 0` and reverts with `Reentered`. The revert unwinds the validator call and the
refinance, so no duplicate loan exists, nothing is repaid twice and the victim is never asked to
lend. `run()` reverts; the victim keeps 1,000 CASH, the attacker gets 0, and NFT 1 never leaves
the attacker's wallet because the seed loan is rolled back too. A merge in its own transaction,
or right after a refinance, still works.

**Provenance.** Gondi's fix PR is in a private repository. The mitigation reviews by oakcobalt
([#92](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/92)), minhquanym
([#62](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/62)) and bin2chen
([#15](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/15)) quote it:
`nonReentrant` on `mergeTranches()` and on `refinancePartial()`, the same as the Code4rena
recommendation. This PoC's reduced `MultiSourceLoan` has no `refinancePartial`, so only
`mergeTranches` changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code.sol](patch/src/test/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code.sol);
[test/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code_patch.sol](test/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reentrant_merge_takes_victim_principal` (control, original code) | PASS: attacker holds 1,000 CASH and NFT 1, victim balance 0, victim loan still recorded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Reentered`; victim keeps 1,000 CASH, attacker 0, no loan stored |
| `test_patched_mergeTranchesStillWorks` (functionality) | PASS: merge moves the loan to id 2, clears id 1, repay returns the NFT |
| `test_patched_refinanceThenMergeStillWorks` (functionality) | PASS: refinance with an honest validator, then a separate merge; one live loan at each step |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the lock check that reverts the
reentrant `mergeTranches` call.

## How to reproduce

```bash
cd 35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code.md
- Code4rena report: https://code4rena.com/reports/2024-04-gondi
- Code4rena issue: https://github.com/code-423n4/2024-04-gondi-findings/issues/27
- Vulnerable function: https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/loans/MultiSourceLoan.sol
