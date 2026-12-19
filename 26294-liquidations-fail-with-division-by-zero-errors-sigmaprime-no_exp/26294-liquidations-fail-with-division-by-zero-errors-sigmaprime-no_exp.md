# Term Finance — a complete liquidation divides by zero and 1000 collateral stays

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Term Finance |
| **Finding** | Sigma Prime term1, AuditVault 26294 |
| **Vulnerable code** | `BatchLiquidation._withinNetExposureCapOnLiquidation` |
| **Harm** | The liquidation reverts and 1000 COLL stays in the locker |
| **Chain** | local synthetic |

## TL;DR

A complete liquidation calls `liquidatorCoverExposure`, which sets the repurchase obligation to 0, and then divides excess equity by the USD value of that obligation. The divisor is 0, so the transaction reverts and the seize of 1000 collateral is undone. The control returns true when the obligation is already 0, and the liquidator receives the 1000.

## The vulnerable code

```solidity
uint256 getBorrowerRepurchaseObligation = servicer.getBorrowerRepurchaseObligation(who);
uint256 excessEquity = 1 ether;
uint256 denom = oracle.usdValueOfTokens(getBorrowerRepurchaseObligation);
// @> VULN: a complete liquidation leaves the repurchase obligation at 0, so this divides by zero
uint256 ratio = excessEquity / denom;
```

The control returns true before the division when the obligation is 0.

## Root cause

The cap check assumes a positive repurchase obligation. The function that runs immediately before it, on a complete liquidation, sets that obligation to 0. Solidity 0.8 reverts on division by zero, so the liquidation cannot complete.

## Preconditions

The locker holds 1000e18 collateral. The borrower has a positive obligation at the start of the call. `batchLiquidation` covers the full exposure and then reads the obligation back. No time warp is required.

## Attack walkthrough

1. 1000e18 collateral is minted into the locker.
2. `batchLiquidation` zeros the obligation and attempts the seize.
3. The cap check reads a 0 obligation and divides by it.
4. The call reverts. The locker still holds 1000e18 and the liquidator holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Locker holds 1000 collateral"] --> B["Cover exposure sets the obligation to 0"]
    B --> C["Seize is attempted"]
    C --> D["VULN: divide by the zero obligation"]
    D --> E["Liquidation reverts and 1000 stays"]
```

## Impact

The 1000e18 collateral cannot be seized. A complete liquidation is impossible, so the underwater position stays open and the collateral stays in the locker. The control pays the liquidator the full 1000e18 and clears the debt.

## Remediation

Return true at the start of `_withinNetExposureCapOnLiquidation` when the repurchase obligation is 0. Sigma Prime retested this as fixed on commit `e883f0e`.

## Fix

**Treat a zero repurchase obligation as inside the exposure cap.** `_withinNetExposureCapOnLiquidation` returns true when the repurchase obligation is 0, before it divides excess equity by the USD value of that obligation. Storage layout and the external interface are unchanged. `BatchLiquidationFixed` is left as it was.

```diff
     function _withinNetExposureCapOnLiquidation(address who) internal view returns (bool) {
         uint256 getBorrowerRepurchaseObligation = servicer.getBorrowerRepurchaseObligation(who);
+        // FIX: a borrower with nothing left to repurchase is inside the cap
+        if (getBorrowerRepurchaseObligation == 0) return true;
         uint256 excessEquity = 1 ether;
         uint256 denom = oracle.usdValueOfTokens(getBorrowerRepurchaseObligation);
-        // @> VULN: a complete liquidation leaves the repurchase obligation at 0, so this divides by zero
         uint256 ratio = excessEquity / denom;
         return ratio <= 1 ether;
     }
```

**Why it stops the exploit.** `batchLiquidation` calls `liquidatorCoverExposure`, which sets the repurchase obligation to 0, then divides `1 ether` of excess equity by `usdValueOfTokens` of that obligation. The early return skips the division, `require(..., "cap")` passes, and the locker transfers 1000e18 collateral to the liquidator. `Exploit.run` still requires that call to fail, so it reverts with `liquidation reverts` and the mint and the seize roll back: the locker holds 0, not a stuck 1000e18. Calling `batchLiquidation` directly on those same contracts pays the liquidator 1000e18 and clears the 500e18 obligation.

**Provenance.** Sigma Prime TRM-04 recommends returning true at the start of `_withinNetExposureCapOnLiquidation` when the repurchase obligation is 0 ([review.pdf](https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf)). The report says a retest of term-finance commit `e883f0e` found the issue resolved; that repository is not public, so this patch follows the recommendation, which is also what `BatchLiquidationFixed` already does. The later public `TermRepoCollateralManager` returns false on a zero obligation and skips the cap check when a full liquidation was decided before the cover. This model always runs the cap check after a full cover, so returning false would still fail `require(..., "cap")` and leave the 1000e18 stuck.

**Verified with Foundry.** The patched copy is [patch/src/test/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no.sol](patch/src/test/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no.sol). [test/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no_patch.sol](test/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no_patch.sol) runs the same `Exploit` against it.

```bash
cd 26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_liquidation_reverts_and_collateral_stays` (control, original code) | PASS: the liquidation reverts, the locker keeps 1000e18, the liquidator holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `liquidation reverts`; the locker holds 0 and the debt stays 500e18; a direct `batchLiquidation` then pays 1000e18 |
| `test_patched_completeLiquidationPaysCollateral` (functionality) | PASS: the liquidator receives 1000e18 and the debt is cleared; a second call, with the obligation already 0, does not revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed liquidation. "Go to the fix" stops on the early return when the repurchase obligation is 0.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf
- Audited commit: term-finance `e57734f`
