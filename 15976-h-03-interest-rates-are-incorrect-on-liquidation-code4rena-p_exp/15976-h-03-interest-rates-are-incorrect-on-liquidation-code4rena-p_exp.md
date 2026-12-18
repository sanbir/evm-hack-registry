# ParaSpace — [H-03] Interest rates are incorrect on Liquidation

> **Vulnerability classes:** vuln/logic/liquidation-logic · genome/liquidation-logic · genome/variant

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p_exp.sol](test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/lending` · genome: `liquidation-logic` · `variant` · `data-corruption/price-manipulation` · `liquidation-underwater`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — every liquidation double-counts repaid liquidity and understates `currentLiquidityRate` |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `LiquidationLogic._burnDebtTokens` — transfer before `updateInterestRates` |
| **Bug class** | Incorrect interest-rate accounting on liquidation |
| **Finding** | Code4rena 2022-11-paraspace · #15976 (H-03) · reporter **csanuragjain** |
| **Report** | [2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `_burnDebtTokens` `safeTransferFrom`s the repayment into the xToken, then calls `updateInterestRates(liquidityAdded)`.
2. `calculateInterestRates` does `balanceOf(xToken) + liquidityAdded`, but the balance already includes the repayment.
3. Available liquidity is too high → utilization and liquidity rate are understated after every liquidation.

---

## The vulnerable code

```solidity
// Transfers the debt asset being repaid to the xToken, where the liquidity is kept
debtAsset.transferFrom(payer, xToken, actualLiquidationAmount); // @> VULN: transfer BEFORE rates
// FIX: updateInterestRates first, then transferFrom
```

---

## Root cause

Interest-rate strategy assumes `liquidityAdded` has **not** yet hit the xToken balance. Liquidation transfers first, so the same amount is counted twice.

---

## Preconditions

- A liquidation that repays variable debt and calls `_burnDebtTokens` with `liquidityAdded > 0`.

---

## Attack walkthrough

1. xToken holds 100; total variable debt 100; liquidator repays 50.
2. Buggy path: transfer then rates → availableLiquidity = (100+50)+50 = 200.
3. Correct path: rates then transfer → availableLiquidity = 100+50 = 150.
4. Buggy liquidity rate is strictly lower than the correct rate.

---

## Diagrams

```mermaid
flowchart TD
    A["Liquidator repays debt asset"] --> B["safeTransferFrom into xToken"]
    B --> C["updateInterestRates liquidityAdded"]
    C --> D["balanceOf xToken + liquidityAdded"]
    D --> E["Double-counted availableLiquidity"]
    E --> F["Understated currentLiquidityRate"]
```

---

## Impact

Protocol interest rates after liquidations are systematically wrong (liquidity rate too low), distorting supply/borrow incentives and reserve accounting.

## Remediation

Transfer the debt asset **after** `updateInterestRates`, matching the non-liquidation repay path.

## Fix

**Update the interest rates before transferring the repayment into the xToken.** In
`burnDebtTokens` the `transferFrom` of the repaid debt asset moves from before the rate
calculation to after it (and after the rate is stored). Nothing else changes: the storage layout,
the interface and the file's line count are as before. This is the fix ParaSpace shipped in
[paraspace-core commit fe9f940](https://github.com/parallel-finance/paraspace-core/commit/fe9f94094a7979f7167a58121eb6c7c483bcbe1a)
(PR #266, "Fix: c4 liquidation interest rate issue").

```diff
     function burnDebtTokens(address payer, uint256 actualLiquidationAmount) external {
         totalVariableDebt -= actualLiquidationAmount;
 
-        // Transfers the debt asset being repaid to the xToken, where the liquidity is kept
-        debtAsset.transferFrom(payer, xToken, actualLiquidationAmount); // @> VULN: transfer BEFORE rates - xToken bal already includes liquidityAdded
-        // FIX: updateInterestRates first, then transferFrom
-
         // Update borrow & supply rate
-        (uint256 liq,) = strategy.calculateInterestRates(
+        (uint256 liq,) = strategy.calculateInterestRates( // FIX: rates first - the xToken balance does not yet include liquidityAdded
             InterestRateStrategy.CalcParams({
                 liquidityAdded: actualLiquidationAmount,
                 liquidityTaken: 0,
                 totalVariableDebt: totalVariableDebt,
                 reserveFactor: RESERVE_FACTOR,
                 reserve: address(debtAsset),
                 xToken: xToken
             })
         );
         lastLiquidityRate = liq;
+
+        // Transfers the debt asset being repaid to the xToken, where the liquidity is kept
+        debtAsset.transferFrom(payer, xToken, actualLiquidationAmount); // FIX: transfer AFTER rates, so liquidityAdded is counted once
+        // (ParaSpace fix fe9f940: updateInterestRates first, then safeTransferFrom)
     }
```

**Why it stops the exploit.** `calculateInterestRates` computes available liquidity as
`balanceOf(xToken) + liquidityAdded`. With the rates computed first, the xToken still holds 100
when the 50 repaid is added, so available liquidity is 150, not 200. Against the 50 of remaining
debt, usage is 0.25 instead of 0.2 and the liquidation stores a liquidity rate of 0.0225 ray
(2.25e25) instead of the understated 0.018 ray (1.8e25). That is the same rate the control path
computes, so the run's check that the liquidation rate is lower reverts with
`buggy understates liquidity rate` and the whole run is rolled back. Repeating the same
liquidation on the patched logic after the revert stores 2.25e25 and leaves the xToken at 150.

**Provenance.** csanuragjain's Code4rena finding (H-03, issue #173) recommends transferring the
debt asset after the interest-rate calculation. ParaSpace made exactly that change in
`LiquidationLogic._burnDebtTokens`: the `safeTransferFrom` block moved from the start of the
function to after `updateInterestRates`. In the PoC's reduced contract, `calculateInterestRates`
plus the `lastLiquidityRate` write stand in for `updateInterestRates`, so the transfer moves below
both.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p.sol](patch/src/test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p.sol);
[test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p_patch.sol](test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: liquidation path stores 1.8e25, control path 2.25e25 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy understates liquidity rate`; debt and xToken untouched; the same liquidation then stores 2.25e25 |
| `test_patched_liquidationRepaysAndRatesMatchReserve` (functionality) | PASS: repayment reaches the xToken (100 → 150), debt 100 → 50, stored rate equals the strategy's rate for the post-liquidation reserve; a second liquidation clears the debt and the rate goes to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed logic. "Go to the fix" stops on the rate calculation, which now runs
before the repayment reaches the xToken.

## Sources

- [AuditVault finding #15976](https://github.com/Auditware/AuditVault/blob/main/findings/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p.md)
- [Code4rena report 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- Vulnerable source: `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/protocol/libraries/logic/LiquidationLogic.sol`
