# Folks Finance: swapped stable-borrow indexes turn a 200 debt into 50 and release 80 more

> **Vulnerability classes:** vuln/logic/incorrect-order-of-operations · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 80 USD drawn from lender cash while the true debt is already 200 against 150 of collateral |
| **Vulnerable contract** | `LoanManager.calcStableBorrowBalance` |
| **Attacker EOA** | `0x6107900000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `calcBorrowBalance` is called with the old index first |

## TL;DR

`calcBorrowBalance` expects `(balance, newIndex, oldIndex)`. `calcStableBorrowBalance` passes the stored index first and the updated index second. A year at 100 percent should turn 100 of principal into 200. The swapped call returns 50. Collateral of 150 then allows another 80 to be borrowed, and liquidation reverts as over-collateralized. The corrected order reports 200 and the extra borrow reverts.

## Background

Immunefi Boost Folks Finance report 34122, submitted 5 August 2024 by Nyksx. `updateLoanBorrowInterests` already calls `calcBorrowBalance` with the new index first. `getLoanLiquidity` does not, so stable loans look healthier as interest accrues.

## The vulnerable code

```solidity
uint256 stableBorrowInterestIndex = MathUtils.calcBorrowInterestIndex(
    loanInterestRate, loanInterestIndex, stableBorrowChangeDelta
);
// @> VULN: loanInterestIndex is the old index, so calcBorrowBalance divides the debt by the updated index
return balance.calcBorrowBalance(loanInterestIndex, stableBorrowInterestIndex);
```

`calcBorrowInterestIndex` returns `2e18` from a stored index of `1e18`. Dividing by that index yields half the principal.

## Root cause

The updated index and the stored index are passed in the opposite order from `updateLoanBorrowInterests`.

## Preconditions

- A stable borrow with principal 100, index `1e18`, and rate `1e18`.
- One year of elapsed time stored on the loan.
- Collateral value 150 and 200 of lender cash in the pool.

## Attack walkthrough

1. `debtOf` builds the new index and calls `calcBorrowBalance` with the indexes swapped. The result is 50.
2. The same numbers in the correct order are 200, which is already above collateral.
3. `borrow(80)` uses the view of 50, so `50 + 80` fits under 150. 80 USD is transferred.
4. `liquidate` reads the swapped debt again and reverts `OverCollateralizedLoan`. Collateral stays.
5. The fixed manager reverts the borrow and leaves the 200 in the pool.

## Diagrams

```mermaid
flowchart TD
    A["One year doubles the stable index"] --> B["VULN passes the old index first"]
    B --> C["Debt views as 50 instead of 200"]
    C --> D["Borrow 80 against 150 of collateral"]
    D --> E["Liquidation reverts as over-collateralized"]
    E --> F["80 USD leaves the lender pool"]
```

## Fix

**Pass the updated stable index first to calcBorrowBalance.** `calcStableBorrowBalance` now calls
`calcBorrowBalance(stableBorrowInterestIndex, loanInterestIndex)`, the order
`updateLoanBorrowInterests` already uses. That one call is the only change: storage layout and
interface are as before. This is the fix Folks Finance shipped
([xchain-contracts commit 919b2ec](https://github.com/Folks-Finance/xchain-contracts/commit/919b2ece3b6ebe05c37bf71189db568a45eba239), PR #220).

```diff
         if (correctOrder) {
             return balance.calcBorrowBalance(stableBorrowInterestIndex, loanInterestIndex);
         }
-        // @> VULN: loanInterestIndex is the old index, so calcBorrowBalance divides the debt by the updated index
-        return balance.calcBorrowBalance(loanInterestIndex, stableBorrowInterestIndex);
+        // FIX: updated index first, stored index second, as in updateLoanBorrowInterests
+        return balance.calcBorrowBalance(stableBorrowInterestIndex, loanInterestIndex);
     }
```

**Why it stops the exploit.** The attack relies on the debt being multiplied by old/new
(1e18/2e18), which shrinks 100 of principal plus a year of 100 percent interest to 50. With the
fix the multiplier is new/old, so `debtOf` returns 200, the same as `trueDebtOf`. Inside
`borrow(80)` the check `150 >= 200 + 80` fails and the call reverts with `over`, which rolls back
`run()`: the borrower receives nothing and the pool keeps its 200 USD. The position now reads as
underwater, so `liquidate` succeeds instead of reverting with `OverCollateralizedLoan`.

**Provenance.** Folks Finance's commit "fix: stable borrow balance increases" swaps the two index
arguments in `UserLoanLogic.calcStableBorrowBalance`, which is also what the Immunefi report
(Boost 34122) recommends. The patch makes the same swap in the PoC's `LoanManager`. The PoC's
`correctOrder` branch, used by the original control test, is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun.sol](patch/src/test/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun.sol);
[test/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun_patch.sol](test/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_shrunk_debt_lets_the_borrower_draw_more` (control, original code) | PASS: debt views as 50 against a true 200, 80 USD drawn, liquidation reverts, collateral stays 150 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `debtOf` returns 200; `run()` reverts with `over`; borrower holds 0 USD, pool keeps 200, principal stays 100; `liquidate` then succeeds |
| `test_patched_stableDebtAccruesAndBorrowsWithinHeadroom` (functionality) | PASS: with 300 collateral a 200 debt can borrow exactly 100 more and not 1 wei more; a zero-rate loan owes its principal and cannot be liquidated |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LoanManager`. "Go to the fix" stops on the corrected call inside
`borrow()`, where the debt now reads as 200.
