# Lend V2: wrong lToken seize amount in cross-chain liquidation

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the `liquidateCalculateSeizeTokens` call site and the Compound-style seize math are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/321 -->

## Root cause

Cross-chain liquidation executes on Chain B (where the debt lives), but the number of collateral lTokens to seize is computed from `params.lTokenToSeize` — the **Chain B** twin of the collateral lToken. `liquidateCalculateSeizeTokens` divides by that lToken's `exchangeRateStored()`, i.e. Chain B's exchange rate, even though the seize is later applied on **Chain A** against a collateral lToken whose exchange rate is different. The vulnerable call, reproduced verbatim:

```solidity
        (uint256 amountSeizeError, uint256 seizeTokens) = LendtrollerInterfaceV2(lendtroller)
@>          .liquidateCalculateSeizeTokens(borrowedlToken, params.lTokenToSeize, params.repayAmount);
```

`seizeTokens` therefore represents a count of *Chain B* collateral lTokens, but it is shipped to Chain A and seized against *Chain A* collateral lTokens one-for-one. Because the two chains' exchange rates diverge, the borrower is seized the wrong amount.

## Why it's exploitable here

The synthetic follows the finding with equal prices on both chains, a 10% liquidation incentive, and diverging collateral exchange rates: Chain B = 0.2, Chain A = 0.4.

1. A liquidator repays `100e18` of the borrower's Chain B debt and passes the Chain B collateral lToken (`lCOL-B`) as `lTokenToSeize`.
2. `seizeTokens = repayAmount * incentive * priceBorrowed / (priceCollateral * exchangeRate)` = `110e18 / 0.2` = **550e18**.
3. Computed correctly against the Chain A collateral lToken (rate 0.4) the seize should be `110e18 / 0.4` = **275e18**.
4. Chain A seizes the full `550e18` from the borrower and credits it to the liquidator — the borrower is robbed of an **extra 275e18** collateral lTokens (2× the correct amount).

Whenever the Chain A rate is higher than Chain B's the borrower is over-seized; whenever it is lower the seize is too small and the liquidation can revert or leave bad debt.

## Attack path

```mermaid
flowchart TD
  S0["Liquidator opens cross-chain liquidation"]
  S1["Validation guard passes"]
  S2["Dispatch to seize core"]
  S3["Seize computed with wrong lToken"]
  S4["Wrong seize sent to Chain A"]
  H["Borrower over-seized 550e18 vs 275e18 — excess handed to liquidator"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xaf38a9c5…`:

1. **L293** — Liquidator opens cross-chain liquidation: The liquidator calls liquidateCrossChain and records repayAmount into the params, targeting a cross-chain borrower whose collateral sits on Chain A.
2. **L309** — Validation guard passes: `_validateAndPrepareLiquidation` only checks the liquidator isn't the borrower and repayAmount > 0, so the malformed cross-chain seize proceeds.
3. **L317** — Dispatch to seize core: `_executeLiquidation` forwards the params into `_executeLiquidationCore`, where the number of collateral lTokens to seize is computed.
4. **L325** — Seize computed with wrong lToken: Root cause: seizeTokens is computed from `params.lTokenToSeize`, the Chain B collateral lToken, whose exchange rate differs from Chain A's, so the count is wrong.
5. **L333** — Wrong seize sent to Chain A: The router sends the miscomputed seizeTokens over LayerZero to Chain A to execute the seize against the borrower's real collateral position.
6. **L352** — Chain A collateral is the target: On Chain A, `_destlToken` is the collateral lToken with the different exchange rate that is actually seized from the borrower.
7. **L374** — Chain B twin has divergent rate: `collateralLTokenB` is the Chain B twin lToken at exchange rate 0.2 versus Chain A's 0.4 — the mismatch the seize calc wrongly reads.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **repay 100e18, seize 550e18 collateral lTokens against the borrower when the correct amount is 275e18 — the borrower is robbed of an extra 275e18 and the liquidator pockets it**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Price the seize with the Chain A collateral lToken that is actually seized.**
`_executeLiquidationCore` now resolves the Chain A twin of the collateral lToken
(`crossChainLTokenMap(params.lTokenToSeize, params.srcEid)`) before the calculation and passes
it to `liquidateCalculateSeizeTokens`, so `seizeTokens` is divided by the exchange rate of the
lToken the seize is applied to. The same address is still sent to Chain A as the seize target.
Storage layout, the external interface and the line numbers are unchanged.

```diff
     function _executeLiquidationCore(LendStorage.LiquidationParams memory params) private {
         // Calculate seize tokens
         address borrowedlToken = lendStorage.underlyingTolToken(params.borrowedAsset);
-
+        address destlToken = lendStorage.crossChainLTokenMap(params.lTokenToSeize, params.srcEid); // Chain A version: the lToken that is actually seized
         (uint256 amountSeizeError, uint256 seizeTokens) = LendtrollerInterfaceV2(lendtroller)
-            .liquidateCalculateSeizeTokens(borrowedlToken, params.lTokenToSeize, params.repayAmount); // @> VULN: seizeTokens computed with Chain B's collateral lToken (params.lTokenToSeize) exchange rate, but the seize is applied to Chain A's collateral lToken (different rate) → wrong amount seized
+            .liquidateCalculateSeizeTokens(borrowedlToken, destlToken, params.repayAmount); // FIX: price and exchange rate of the Chain A collateral lToken
 
         require(amountSeizeError == 0, "Seize calculation failed");
 
         // ...
             params.storedBorrowIndex,
             0,
             params.borrower,
-            lendStorage.crossChainLTokenMap(params.lTokenToSeize, params.srcEid), // Convert to Chain A version before sending
+            destlToken, // Chain A version, resolved above
             msg.sender,
             params.borrowedAsset,
             ContractType.CrossChainLiquidationExecute
```

**Why it stops the exploit.** The liquidator repays the same `100e18` and passes the same Chain B
lToken (`lCOL-B`, rate 0.2). The seize is now priced with `lCOL-A` (rate 0.4):
`100e18 × 1.1 / 0.4 = 275e18`, so Chain A takes 275e18 lCOL-A from the borrower instead of 550e18
and the liquidator gets only what the repaid debt plus the 10% incentive is worth. The PoC's
`run()` requires the 550e18 over-seizure, so on the patched code it reverts with
`seize calc did not use Chain B rate` and nothing is seized.

**Provenance.** Sherlock issue
[#321](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/321) (H-5)
recommends either computing the seize on Chain A or using the Chain A lToken in the calculation;
the patch takes the second option. The sponsor confirmed the issue and Sherlock links a fix commit
(`tenfinance/Lend-V2@8df0853`), but that repository is not public, so its change could not be
checked or copied. In this synthetic both chains share one EVM, so the router can read the
Chain A lToken's rate directly; in the real deployment Chain B cannot read Chain A's
`exchangeRateStored()`, and the same calculation has to run in Chain A's liquidation handler
(the recommendation's first option).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain.sol](patch/src/test/58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain.sol);
[test/58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain_patch.sol](test/58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_wrongCrossChainSeizeAmount_overSeizesBorrower` (control, original code) | PASS: seize 550e18 vs correct 275e18; borrower loses 550e18, 275e18 of it excess |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `seize calc did not use Chain B rate`; replaying the liquidation seizes exactly 275e18 lCOL-A |
| `test_patched_seizeFollowsChainARate` (functionality) | PASS: Chain A rate 0.1 vs Chain B 0.2 seizes 1100e18 (was under-seized at 550e18); equal rates still seize 550e18; both guards still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the `liquidateCalculateSeizeTokens`
call that now gets the Chain A lToken.
