# Term Finance — 500 excess collateral stays locked after the loan is repaid

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Term Finance |
| **Finding** | Sigma Prime term1, AuditVault 26296 |
| **Vulnerable code** | `TermRepoLocker.externalUnlockCollateral` |
| **Harm** | Unlock reverts and 500 COLL stays in the locker |
| **Chain** | local synthetic |

## TL;DR

After liquidation the repurchase obligation is 0 and 500 collateral is still in the locker, marked for the borrower. `externalUnlockCollateral` reverts `ZeroBorrowerRepurchaseObligation` whenever that obligation is 0, so the borrower cannot take the 500. The control skips that check and transfers the 500 to the borrower.

## The vulnerable code

```solidity
// @> VULN: a fully repaid borrower still reverts, so leftover collateral cannot move
if (servicer.getBorrowerRepurchaseObligation(borrower) == 0) {
    revert ZeroBorrowerRepurchaseObligation();
}
coll.transfer(borrower, amount);
```

The control transfers the collateral without that revert.

## Root cause

The zero check was meant to block an unlock when there is no loan, but a liquidation or default can repay the loan without taking every unit of collateral. Zero is then the state in which the excess should be withdrawable, and it is exactly the state the check rejects.

## Preconditions

The borrower's repurchase obligation is 0. The locker holds 500e18 of their collateral. The borrower calls `externalUnlockCollateral` for 500e18.

## Attack walkthrough

1. 500e18 is minted into the locker. The obligation is already 0.
2. The unlock reads the obligation and takes the revert branch.
3. The call fails. The locker still holds 500e18 and the borrower holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Loan repaid, 500 collateral left in the locker"] --> B["Borrower calls externalUnlockCollateral"]
    B --> C["VULN: obligation 0 reverts"]
    C --> D["500 stays in the locker"]
    D --> E["Control pays the 500 to the borrower"]
```

## Impact

The borrower cannot recover 500e18 of excess collateral. It remains in the locker after the debt is gone. The control pays that 500e18 to the borrower and leaves the locker empty.

## Remediation

Allow the withdrawal when the repurchase obligation is 0 because liquidation or default already repaid it. Sigma Prime records the fix in PR 757.

## Fix

**Unlock leftover collateral when the repurchase obligation is zero.** `externalUnlockCollateral` no longer reverts `ZeroBorrowerRepurchaseObligation` when `getBorrowerRepurchaseObligation` is 0. The transfer is the only change: the storage layout, the function signature, and `TermRepoLockerFixed` are as before. This is the behavior [TermRepoCollateralManager.externalUnlockCollateral](https://github.com/term-finance/term-finance-contracts/blob/f766367dfc33ba7b93f6e29f27f12e65c132d242/contracts/TermRepoCollateralManager.sol#L286-L321) has in tag 0.5.32: a zero repurchase obligation does not block the unlock.

```diff
     function externalUnlockCollateral(address borrower, uint256 amount) external {
-        // @> VULN: a fully repaid borrower still reverts, so leftover collateral cannot move
-        if (servicer.getBorrowerRepurchaseObligation(borrower) == 0) {
-            revert ZeroBorrowerRepurchaseObligation();
-        }
+        // FIX: obligation 0 after liquidation or default is exactly when excess may leave
         coll.transfer(borrower, amount);
     }
```

**Why it stops the exploit.** The run mints 500e18 COLL into the locker while the repurchase obligation is already 0, then requires that `externalUnlockCollateral` reverts. The old check did revert, so the 500e18 stayed in the locker and the borrower held 0. The call now transfers the 500e18. `require(!ok, "unlock reverts")` therefore fails, and the whole run is rolled back, so the 500e18 does not stay in the locker. The same inputs, without that check, pay 500e18 to the borrower and leave the locker empty.

**Provenance.** Sigma Prime TRM-06 says a borrower must be able to withdraw leftover collateral after liquidation or default has repaid the repurchase obligation. The report's resolution says PR 757. That PR is not in the public [term-finance-contracts](https://github.com/term-finance/term-finance-contracts) history, which starts at the 2023-10-17 import. Tag 0.5.32 (commit `f766367`) already unlocks in that state: it does not revert on a zero obligation, it skips the encumbrance decrement because liquidation already unencumbered the collateral, and it still checks the maintenance ratio. This reduction has no encumbrance ledger and no shortfall check, so the patch removes only the incorrect revert. `TermRepoLockerFixed` is left as the existing control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio.sol](patch/src/test/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio.sol);
[test/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio_patch.sol](test/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio_patch.sol)
runs the same `Exploit` against it.

```bash
cd 26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_excess_stays_after_repayment` (control, original code) | PASS: locker holds 500e18, borrower holds 0 |
| `test_control_pays_excess_when_obligation_is_zero` (control, original fixed contract) | PASS: borrower receives 500e18, locker left at 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `unlock reverts`; the same inputs then pay 500e18 to the borrower and leave 0 in the locker |
| `test_patched_excessWithdrawsWhenRepaid` (functionality) | PASS: a repaid borrower withdraws 200e18 then the remaining 300e18; an open obligation of 100e18 still unlocks 40e18 of 80e18 and stays 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed locker. "Go to the fix" stops on `coll.transfer`, which now sends the 500 COLL when the repurchase obligation is 0.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf
- Audited commit: term-finance `e57734f`
