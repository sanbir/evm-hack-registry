# Gondi — a signed 365-day offer is filled for 730 days

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/logic/fee-calculation

> **Reproduction:** cheatcode-free local synthetic. `_validateOfferExecution` only rejects `offer.duration == 0`. The loan is stored at `executionData.duration`. Full trace: [output.txt](output.txt). PoC: [test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution_exp.sol](test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution.md -->
<!-- date: 2024-04 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/lending` · `platform/code4rena` · `has/github` · `severity/high` · genome: `wrong-condition` · `direct-drain` · `liquidation-underwater` · `oracle-freshness`

## Key info

| | |
|---|---|
| **Protocol** | Gondi MultiSourceLoan |
| **Finding** | Code4rena 2024-04 Gondi H-13, AuditVault 35215 |
| **Vulnerable code** | `MultiSourceLoan._validateOfferExecution` / `_processOffersFromExecutionData` |
| **Harm** | A 365-day offer is stored for 730 days. Extra interest is 100 WETH on 1,000 WETH at 1,000 bps |
| **Chain** | local synthetic |

## TL;DR

The lender signs a loan offer whose `duration` is 365 days. That field is in the offer hash. `emitLoan` takes a separate execution duration and only checks that `offer.duration` is not zero. The borrower passes 730 days. Max interest is `principal + getInterest(apr, executionDuration)`: 200 WETH instead of 100 WETH. The extra 100 WETH is escrowed on the loan, and the stored duration is a year past the signature. Requiring `executionDuration <= offer.duration` reverts the same call.

## The vulnerable code

Audited `_validateOfferExecution` rejects only `offer.duration == 0`. `_processOffersFromExecutionData` then adds interest using `_duration` from the execution data, and stores that value on the loan.

```solidity
if (offer.duration == 0) {
    revert("zero duration");
}
// @> VULN: executionDuration is not required to be <= offer.duration
uint256 booked = amount + getInterest(amount, offer.aprBps, executionDuration);
// FIX: require(executionDuration <= offer.duration) before this interest is booked.
```

`getInterest` is the audited formula `amount * aprBps * duration / (10_000 * 365 days)`. At 1,000 WETH and 1,000 bps, 365 days is 100 WETH and 730 days is 200 WETH.

The offer hash is the audited `LoanOffer` typehash, including `duration` and an empty validators array. The digest uses name `GONDI_MULTI_SOURCE_LOAN`, version `3`, chain id 1, and the loan contract. The embedded signature recovers lender `0xf39F…2266`. The forge test checks it against `vm.sign`.

## Root cause

The signature binds `offer.duration`. The value copied onto the loan is `executionData.duration`, and no check relates the two. A nonzero signed duration does not cap the term the borrower can set.

## Preconditions

The lender has signed offer id 7: principal 1,000 WETH, fee 0, APR 1,000 bps, duration 365 days, and has approved the loan for 1,000 WETH. The borrower sets the execution duration to 730 days. Both happen in one block. Interest is a function of the stored duration, not of time passing.

## Attack walkthrough

1. The signed offer duration is 365 days. `ecrecover` returns the lender.
2. `offer.duration == 0` does not revert.
3. Interest is booked on 730 days: principal 1,000 WETH plus 200 WETH. The signed interest is 100 WETH. The gap is 100 WETH.
4. `storedDuration` is 730 days. `signedDuration` is 365 days. The loan ends one year later than the signature.
5. The lender's 1,000 WETH is transferred to the borrower. The loan then escrows the 100 WETH extra interest.

The control requires `executionDuration <= offer.duration` and reverts 730 days against a 365-day offer. No WETH moves.

## Diagrams

```mermaid
flowchart TD
    A["Lender signs a 365 day offer"] --> B["Borrower sets execution duration to 730 days"]
    B --> C["The zero-duration check does not revert"]
    C --> D["Interest is booked on 730 days"]
    D --> E["Extra interest is 100 WETH"]
    E --> F["The loan stores the longer term and escrows the 100 WETH"]
```

## Impact

The lender's 1,000 WETH is committed for 730 days instead of 365. Interest at 1,000 bps is 200 WETH instead of 100 WETH. The extra 100 WETH is escrowed on the loan. Default can be pursued a year later than the signed offer allowed.

## Remediation

Require `executionData.duration <= offer.duration` for every offer in the execution, which is the check Gondi added.

## Fix

**Reject an execution duration longer than the signed offer duration.** `_validateOfferExecution`
now receives the execution duration, and its zero-duration check gains a second condition:
`offer.duration == 0 || _duration > offer.duration` reverts with `invalid duration`. `emitLoan`
passes `executionDuration` in. Nothing else changes: no storage layout change, and `emitLoan`
keeps its interface. This is the fix Gondi shipped (florida-contracts PR #382, confirmed in the
[C4 mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/91)).

```diff
-    /// Audited _validateOfferExecution duration check, and nothing else on duration.
-    function _validateOfferExecution(LoanOffer calldata offer, bytes calldata signature) private view {
+    /// _validateOfferExecution duration check as Gondi fixed it: the execution term must fit the signed term.
+    function _validateOfferExecution(LoanOffer calldata offer, uint256 _duration, bytes calldata signature) private view {
         this.checkSignature(offer.lender, hashOffer(offer), signature);
         require(block.timestamp <= offer.expirationTime, "offer expired");
-        if (offer.duration == 0) {
-            revert("zero duration");
+        if (offer.duration == 0 || _duration > offer.duration) { // FIX: execution duration <= signed duration
+            revert("invalid duration");
         }
         if (offer.aprBps == 0) {
             revert("zero interest");
         }
         require(offer.principalAddress == address(token), "token");
     }
 
     function emitLoan(LoanOffer calldata offer, uint256 executionDuration, bytes calldata signature) external {
-        _validateOfferExecution(offer, signature);
+        _validateOfferExecution(offer, executionDuration, signature);
         uint256 amount = offer.principalAmount;
-        // @> VULN: executionDuration is not required to be <= offer.duration
+        // executionDuration <= offer.duration was enforced by _validateOfferExecution above
         uint256 booked = amount + getInterest(amount, offer.aprBps, executionDuration);
```

**Why it stops the exploit.** The attack fills the lender's 365-day signature with an execution
duration of 730 days. The signature still verifies, but the duration check now compares the two:
730 days > 365 days, so `emitLoan` reverts with `invalid duration` before any interest is booked
or any WETH moves. The whole run is rolled back: no 200 WETH of booked interest, 0 WETH escrowed
instead of 100, and with the lender's 1,000 WETH posted the lender keeps all of it. A fill one
second past the signed term already reverts; a fill at exactly 365 days goes through.

**Provenance.** Gondi's mitigation changed the check in `_validateOfferExecution` to
`if (offer.duration == 0 || _duration > offer.duration) revert InvalidDurationError();` and passed
`executionData.duration` in. The fix PR is in a private repository; the code is quoted in the C4
mitigation reviews ([#91](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/91),
[#61](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/61)), which confirm
it. The synthetic uses string reverts, so `InvalidDurationError` becomes `"invalid duration"`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution.sol](patch/src/test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution.sol);
[test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution_patch.sol](test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_loan_runs_a_year_past_the_signature` (control, original code) | PASS: stored 730 days against signed 365 days, 100 WETH extra interest escrowed, 1,200 WETH booked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `invalid duration`; nothing stored or escrowed; with 1,000 WETH posted the lender keeps it; 365 days + 1 second also reverts |
| `test_patched_fillAtSignedDurationWorks` (functionality) | PASS: a 365-day fill pays the borrower 1,000 WETH and books 1,100 WETH with 0 extra interest; a zero-duration offer still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed loan. "Go to the fix" stops on the duration check that rejects
730 days against the signed 365.

## How to reproduce

```bash
cd 35215-h-13-processoffersfromexecutiondata-lack-of-check-execution_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution.md
- Code4rena report: https://code4rena.com/reports/2024-04-gondi
- Finding issue: https://github.com/code-423n4/2024-04-gondi-findings/issues/28
- Validation: https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/loans/MultiSourceLoan.sol
- Offer hash: https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/utils/Hash.sol
