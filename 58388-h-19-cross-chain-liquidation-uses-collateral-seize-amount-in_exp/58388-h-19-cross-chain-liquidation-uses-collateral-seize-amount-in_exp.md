# LEND: cross-chain liquidation books the seize as the repay

> **Vulnerability classes:** `vuln/logic/liquidation-logic` · `vuln/bridge/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Borrower debt falls by 150 while only 100 was repaid. Lenders are short 50 |
| **Vulnerable contract** | `CrossChainRouter._handleLiquidationExecute` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the liquidator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The return LayerZero payload reuses the seize amount as the debt repay |

## TL;DR

A cross-chain liquidation tells the collateral chain how many collateral tokens to seize. That amount is correct on the way out. On the way back, `_handleLiquidationExecute` sends the same `payload.amount` and `_handleLiquidationSuccess` passes it to `repayCrossChainBorrowInternal` as the repay. The liquidator paid 100. Debt is reduced by the 150 seize. The borrower owes 50 less than the cash that came in. This run does not mint a profit token. The gap is the debt accounting.

## The vulnerable code

```solidity
collateral.transfer(liquidator, liquidatorShare);
_send(amount, LIQUIDATION_SUCCESS, repayAmount); // @> VULN: success payload reuses the seize amount
```

`repayAmount` is still in scope. The return message should carry it:

```diff
- _send(amount, LIQUIDATION_SUCCESS, repayAmount);
+ _send(repayAmount, LIQUIDATION_SUCCESS, repayAmount);
```

## Root cause

One `Payload.amount` field is used for two different quantities. `_executeLiquidationCore` correctly puts `seizeTokens` in it for the collateral chain. `_handleLiquidationExecute` then forwards that field unchanged, and the debt chain treats it as the repayment. The two numbers differ whenever the liquidation incentive is not 1.

## Preconditions

- The borrower owes 200 on the debt chain and has collateral on the other chain.
- The liquidator repays 100. The comptroller's seize for that repay is 150.
- Protocol seize share is 10 percent, so the liquidator receives 135 collateral. That premium is intended. The bug is the extra 50 of debt that is erased.

## Attack walkthrough

1. The router pulls 100 debt tokens from the liquidator. `cashIn` is 100.
2. The execute message carries 150, the seize. The collateral leg keeps a 15 protocol share and pays the liquidator 135.
3. The success message sends 150, not the 100 repay.
4. `repayCrossChainBorrowInternal` subtracts 150 from the 200 debt. Debt left is 50. It should be 100.
5. `debtReducedBy - cashIn` is 50.

## Diagrams

```mermaid
flowchart TD
    A["Liquidator repays 100"] --> B["Seize is calculated as 150 collateral"]
    B --> C["Collateral chain seizes 150 and pays the liquidator 135"]
    C --> D["VULN the return message sends 150 instead of the 100 repay"]
    D --> E["Debt falls by 150"]
    E --> F["Lenders are short 50"]
```

## Impact

Lenders' books drop by 50 more than the cash the liquidation brought in. The borrower owes 50 instead of 100. The liquidator's 135 collateral is the normal 10 percent protocol share taken out of a 150 seize, not the accounting gap. Repeat the liquidation and the gap scales with the difference between seize and repay.

## Fix

**Send the repay amount, not the seize amount, in the liquidation success message.**
`_handleLiquidationExecute` now passes `repayAmount` to the `LIQUIDATION_SUCCESS` message instead
of `amount`, which on the collateral leg is the seize. That is the only change: the execute message,
the protocol seize share, the liquidator's collateral, the storage layout and the interface are as
before.

```diff
         uint256 liquidatorShare = amount - protocolSeizeShare;
         collateral.transfer(liquidator, liquidatorShare);
         seizedForLiquidator = liquidatorShare;
-        _send(amount, LIQUIDATION_SUCCESS, repayAmount); // @> VULN: success payload reuses the seize amount. FIX: send repayAmount.
+        _send(repayAmount, LIQUIDATION_SUCCESS, repayAmount); // FIX: the success payload carries the repay, not the seize
     }
```

**Why it stops the exploit.** The harm is the debt chain booking the 150 seize as the repayment.
With the fix the success message carries the 100 the router escrowed from the liquidator, so
`repayCrossChainBorrowInternal` takes debt from 200 to 100 and `debtReducedBy` equals `cashIn`.
The collateral leg still pays the liquidator 135 and keeps the 15 protocol share. The run's check
that debt fell by the seize (`require(debtReducedBy == 150 ether)`) reverts with
`reduced by seize`, and the whole liquidation is rolled back: the borrower still owes 200.

**Provenance.** The Sherlock finding ([issue 836](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/836))
recommends encoding the repay amount instead of `payload.amount` in the `LiquidationSuccess`
message. The sponsor reports a fix in `tenfinance/Lend-V2` commit `8df0853`, but that repository
is not public, so the shipped diff could not be checked. The recommendation's sample code uses
`params.repayAmount`, which is not in scope in the real `_handleLiquidationExecute` (it only has
the decoded payload). In this PoC the repay amount reaches the collateral leg as `repayAmount`,
so the patch sends that.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in.sol](patch/src/test/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in.sol);
[test/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in_patch.sol](test/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_debt_falls_by_the_seize_not_the_repay` (control, original code) | PASS: cash in 100, debt reduced by 150, debt left 50, gap 50 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reduced by seize`; debt stays 200. The same liquidation without the exploit's checks leaves debt at 100, gap 0 |
| `test_patched_liquidationRepaysExactlyTheRepay` (functionality) | PASS: two 100 liquidations take debt 200 to 100 to 0, liquidator gets 135 collateral each time, router keeps the 15 share; a third reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the success message that now sends the
100 repay.

## How to reproduce

```bash
cd 58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in_exp
forge test -vv
```

`test_debt_falls_by_the_seize_not_the_repay` asserts cash in is 100, debt reduced is 150, debt left is 50, and the gap is 50.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in.md
- Sherlock judging issue 836: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/836
- Router: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CrossChainRouter.sol#L312
