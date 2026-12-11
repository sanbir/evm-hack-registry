# Lend V2: cross-chain liquidation reduces debt by the collateral seized

> **Vulnerability classes:** vuln/logic · vuln/accounting · cross-chain-message
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the cross-chain liquidation functions of `CrossChainRouter` (`_executeLiquidationCore`, `_handleLiquidationExecute`, `_handleLiquidationSuccess`, `repayCrossChainBorrowInternal`) are reproduced **verbatim** (the finding's anchor line marked `@>`) with faithful minimal doubles and an in-process LayerZero transport; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/836 -->

## Root cause

Cross-chain liquidation reuses a single generic `Payload.amount` field across every LayerZero hop. `_executeLiquidationCore` writes `seizeTokens` (the amount of collateral to seize, in collateral-lToken units) into that field, and the return hop hands the very same value to `repayCrossChainBorrowInternal` as the repay amount — so the borrower's debt is reduced by the collateral seized, not by the liquidator's actual `params.repayAmount`. The vulnerable send, reproduced verbatim from the finding's Root Cause:

```solidity
        // Send message to Chain A to execute the seize
        _send(
            params.srcEid,
@>          seizeTokens,
            params.storedBorrowIndex,
            0,
            params.borrower,
            lendStorage.crossChainLTokenMap(params.lTokenToSeize, params.srcEid), // Convert to Chain A version before sending
            msg.sender,
            params.borrowedAsset,
            ContractType.CrossChainLiquidationExecute
        );
```

Placing `seizeTokens` here is correct for the seize step on Chain A. The bug is that the return hop (`_handleLiquidationExecute`) forwards this same `payload.amount` back to Chain B, where `_handleLiquidationSuccess` passes it straight into `repayCrossChainBorrowInternal` as the debt repay amount.

## Why it's exploitable here

Following the finding's worked example — `liquidationIncentive = 1.08`, equal borrowed/collateral prices, `exchangeRate = 1`:

1. A liquidator initiates a cross-chain liquidation with `repayAmount = 500e18` against a borrower whose Chain B debt principle is `1000e18`.
2. `liquidateCalculateSeizeTokens` computes `seizeTokens = 500e18 * 1.08 = 540e18` of collateral to seize.
3. `540e18` is packed into `Payload.amount`, seized on Chain A, then bounced back unchanged and consumed by `repayCrossChainBorrowInternal` as the repay amount.
4. The borrower's debt is reduced by `540e18` instead of the `500e18` actually repaid — a `40e18` discrepancy of debt erased with **no matching repayment**, corrupting protocol accounting (over-repayment here; under-repayment whenever `seizeTokens < repayAmount`).

## Attack path

```mermaid
flowchart TD
  S0["Seize amount scaled from repay"]
  S1["Repay signal reports seize amount"]
  S2["Seize amount reused as repay"]
  S3["Chain A forwards the seize amount"]
  S4["Load borrower's debt position"]
  H["Debt cut by 540e18 seized, not 500e18 repaid"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xd3760b84…`:

1. **L58** — Seize amount scaled from repay: The liquidation math scales the 500e18 repayAmount by the 1.08 incentive, computing seizeTokens = 540e18 of collateral to seize.
2. **L294** — Repay signal reports seize amount: RepaySuccess fires when the borrow is repaid; its reported amount becomes the 540e18 seize value, masking the mis-accounting as a normal repayment.
3. **L327** — Seize amount reused as repay: Root cause: seizeTokens (540e18 collateral) is packed into the generic Payload.amount and later consumed as the debt repay amount, cutting debt by the seize value.
4. **L368** — Chain A forwards the seize amount: Chain A executes the seize, emits LiquidateBorrow, then sends the same payload.amount (still 540e18 seizeTokens) back to Chain B as the repay message.
5. **L448** — Load borrower's debt position: Back on Chain B, `_getBorrowDetails` loads the borrower's cross-chain borrow (principle 1000e18) so the incoming repay message can be applied.
6. **L523** — Same amount reused everywhere: Every hop, even this failure-bounce path, reuses one generic payload.amount, so the 1000e18 debt is cut by 540e18 seized, not the 500e18 repaid.

## Fix

**Carry the liquidator's repay amount back to Chain B instead of seizeTokens.**
`_executeLiquidationCore` now also sends `params.repayAmount` next to `seizeTokens`. It goes in
the payload's `collateral` field, which liquidation messages leave at 0 and never read.
`_handleLiquidationExecute` on Chain A sends that value back in the `LiquidationSuccess`
message instead of reusing `payload.amount`. The seize hop still carries `seizeTokens`, so
Chain A seizes the same collateral as before. The storage layout, the payload encoding and the
external interface are unchanged. The other changed lines in the diff are comments.

```diff
         _send(
             params.srcEid,
-            seizeTokens, // @> VULN: seizeTokens (collateral units) is put in Payload.amount and later reused as the debt REPAY amount, so debt is cleared by the seize amount, not params.repayAmount
+            seizeTokens, // amount = collateral to seize on Chain A (seize hop only)
             params.storedBorrowIndex,
-            0,
+            params.repayAmount, // FIX: carry the liquidator's repay amount in the otherwise-unused collateral field
             params.borrower,
 ...
         _send(
             srcEid,
-            payload.amount, // @> reuses seizeTokens as the "repay" amount sent back to Chain B (should be params.repayAmount)
+            payload.collateral, // FIX: send back the repay amount (params.repayAmount), not seizeTokens
             0,
             0,
             payload.sender,
```

**Why it stops the exploit.** The harm is the return hop: Chain B passed the 540e18 seize amount
to `repayCrossChainBorrowInternal`, so a 500e18 repayment cut the 1000e18 debt by 540e18. With
the fix the return message carries 500e18. The liquidator pays 500e18 and the principle
becomes 500e18. The PoC's check that the debt fell by `seizeTokens` (`require(debtReducedBy ==
seizeTokens)`) reverts with `debt not reduced by seize amount`, and the whole run is rolled
back. No 40e18 DEBTERR is marked to the sink. Run directly by an honest liquidator, the same
liquidation completes. The debt falls by exactly 500e18, and Chain A still seizes 540e18 of
collateral (15.12e18 protocol share, 524.88e18 to the liquidator). A full 1000e18 liquidation
also completes now. On the original code it reverts with `Repay amount exceeds borrow`,
because the return hop asks to repay 1080e18 against a 1000e18 debt.

**Provenance.** The finding ([Sherlock issue #836](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/836))
recommends sending `params.repayAmount` back to Chain B in the `LiquidationSuccess` message.
The issue thread says the protocol fixed it in `tenfinance/Lend-V2` commit `8df0853`. That
repository is private, so the shipped code could not be checked. The recommendation's sample
code does not compile as written: `_handleLiquidationExecute` runs on Chain A, where no
`params` exists. The patch keeps its intent and carries the repay amount through the seize hop
in the unused `collateral` field. In the real router that field is 0 in liquidation messages
and is not read on the liquidation path.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized.sol](patch/src/test/58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized.sol);
[test/58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized_patch.sol](test/58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_debtReducedBySeizeNotRepay` (control, original code) | PASS: repayAmount 500e18, seizeTokens 540e18, debt reduced by 540e18, 40e18 DEBTERR marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `debt not reduced by seize amount`; debt stays 1000e18, 0 DEBTERR marked |
| `test_patched_liquidationRepaysRepayAmount` (functionality) | PASS: liquidator pays 500e18, debt 1000e18 → 500e18; 540e18 collateral seized (15.12e18 protocol, 524.88e18 liquidator) |
| `test_patched_fullLiquidationRepaysWholeDebt` (functionality) | PASS: a 1000e18 liquidation repays the whole debt and seizes 1080e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the return hop that now sends the
repay amount instead of `seizeTokens`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **liquidator repays 500e18, but the borrower's debt is reduced by the 540e18 seize amount — a 40e18 mis-accounting with no matching repayment**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
