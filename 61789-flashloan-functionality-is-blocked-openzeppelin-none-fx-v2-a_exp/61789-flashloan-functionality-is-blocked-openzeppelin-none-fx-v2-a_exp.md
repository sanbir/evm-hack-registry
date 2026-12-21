# f(x) v2 flash loans revert on an honest repayment

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/dos/griefing

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a.md -->
<!-- date: 2025-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 900 fxUSD of arbitrage is not realized. The treasury collects 0 of the 100 fxUSD fee |
| **Vulnerable contract** | `FlashLoans.flashLoan` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · one block · 2025-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Repayment is measured against the pre-loan balance |

## TL;DR

`flashLoan` stores `prevBalance` before it sends the principal. After the callback, `returnedAmount` is `balanceAfter - prevBalance`. That difference is only the fee. The check `returnedAmount < amount + fee` is therefore true for every honest repayment, and the loan reverts `ErrorInsufficientFlashLoanReturn`.

A borrower who flashes 100000 fxUSD, is paid 1000 fxUSD by an arb desk, and returns 100100 fxUSD still reverts. Their net of 900 fxUSD never settles, and the treasury fee of 100 stays uncollected. Sampling `prevBalance` after the transfer lets the same repayment succeed: the borrower keeps 1000, a 900 gain over the 100 fee, and the treasury receives 100.

## The vulnerable code

```solidity
uint256 prevBalance = token.balanceOf(address(this));
uint256 fee = flashFee(address(token), amount);
require(token.transfer(receiver, amount), "send");
// callback returns principal + fee
uint256 returnedAmount = token.balanceOf(address(this)) - prevBalance;
// @> VULN: returnedAmount is only the fee, so amount + fee never fits
if (returnedAmount < amount + fee) {
    revert("ErrorInsufficientFlashLoanReturn");
}
```

## Root cause

The surplus over the pre-loan balance is the fee, not the principal plus the fee. The comparison still demands both.

## Preconditions

- The pool holds the principal. Here, 1000000 fxUSD.
- The borrower can return principal plus fee. The fee is 0.1 percent, 100 fxUSD on a 100000 draw.

## Attack walkthrough

1. Seed the pool with 1000000 fxUSD and the arb desk with 1000. Prefund the borrower with the 100 fee.
2. `flashLoan` sends 100000. The callback is paid 1000 and returns 100100.
3. `returnedAmount` is 100. `100 < 100100`, so the call reverts and every transfer rolls back.
4. Borrower balance is still 100. Desk balance is still 1000. Treasury balance is 0. Missed net is 900.
5. Control: `prevBalance` is taken after the transfer. The same inputs leave the borrower with 1000, the desk with 0, the treasury with 100, and the pool with its 1000000.

## Diagrams

```mermaid
flowchart TD
    Seed[Pool holds 1000000 fxUSD] --> Draw[Borrower draws 100000 and returns 100100]
    Draw --> Delta[Returned amount is only the 100 fee]
    Delta --> Revert[The loan reverts and the 900 net never settles]
    Revert --> Fix[Sampling the balance after the transfer collects the 100 fee]
```

## Impact

Flash loans cannot be repaid at the quoted fee. In this run the borrower misses 900 fxUSD and the treasury misses the 100 fxUSD fee. The fixed accounting realizes both numbers.

## Remediation

Read `prevBalance` after the principal transfer, which is what the f(x) pull request did. The check can then stay `returnedAmount < amount + fee`.

## Fix

**Sample `prevBalance` after the principal transfer.** `flashLoan` now computes the fee, sends the principal, and only then records the pool balance. The check stays `returnedAmount < amount + fee`. Storage layout and the external interface are unchanged. `FixedFlashLoans` is left as the control. This is the fix f(x) shipped ([pull request 17](https://github.com/AladdinDAO/fx-protocol-contracts/pull/17), commit [42ca06f](https://github.com/AladdinDAO/fx-protocol-contracts/commit/42ca06f6e863326771a29c2c32b79f84b2f9ad09)).

```diff
     function flashLoan(address receiver, uint256 amount, bytes calldata data) external returns (bool) {
-        uint256 prevBalance = token.balanceOf(address(this));
         uint256 fee = flashFee(address(token), amount);
         require(token.transfer(receiver, amount), "send");
+        uint256 prevBalance = token.balanceOf(address(this));
         require(
             Borrower(receiver).onFlashLoan(msg.sender, address(token), amount, fee, data)
                 == Borrower(receiver).CALLBACK(),
             "callback"
         );
         uint256 returnedAmount = token.balanceOf(address(this)) - prevBalance;
-        // @> VULN: returnedAmount is only the fee, so amount + fee never fits
+        // FIX: prevBalance is sampled after the principal leaves, so returnedAmount is principal + fee
         if (returnedAmount < amount + fee) {
             revert("ErrorInsufficientFlashLoanReturn");
         }
```

**Why it stops the exploit.** The borrower still draws 100000 fxUSD, is paid 1000 by the desk, and returns 100100. `prevBalance` is now the post-transfer balance, so `returnedAmount` is 100100 rather than the 100 fee alone. The check passes, the treasury receives 100, the pool keeps its 1000000, and the borrower keeps 1000. The run's own check that the loan reverted (`require(loanReverted, "loan should revert")`) then fails and the run is rolled back. A repayment of only the fee still reverts `ErrorInsufficientFlashLoanReturn`.

**Provenance.** OpenZeppelin recommended changing the check to `returnedAmount < fee`. AladdinDAO instead moved `prevBalance` to after the transfer and kept `returnedAmount < amount + fee`. The patch applies that shipped reorder.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a.sol](patch/src/test/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a.sol); [test/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a_patch.sol](test/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: loan reverts; borrower 100, desk 1000, treasury 0; missed net 900 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `loan should revert`; the same steps leave the borrower with 1000, the desk with 0, the treasury with 100, and the pool with 1000000 |
| `test_patched_honestRepaymentSucceeds` (functionality) | PASS: honest repayment succeeds and the fee is collected; returning only the fee still reverts `ErrorInsufficientFlashLoanReturn` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed lender. "Go to the fix" stops on the `prevBalance` sample that now runs after the principal transfer.

## How to reproduce

```bash
cd evm-hack-registry/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a_exp
forge test -vv
```

## Sources

- [AuditVault finding 61789](https://github.com/Auditware/AuditVault/blob/main/findings/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a.md)
- [OpenZeppelin f(x) v2 audit](https://blog.openzeppelin.com/fx-v2-audit)
- [FlashLoans.sol at 56a47eab](https://github.com/AladdinDAO/fx-protocol-contracts/blob/56a47eab8d10334e479df83a2b13a8b68ce390e9/contracts/core/FlashLoans.sol)
