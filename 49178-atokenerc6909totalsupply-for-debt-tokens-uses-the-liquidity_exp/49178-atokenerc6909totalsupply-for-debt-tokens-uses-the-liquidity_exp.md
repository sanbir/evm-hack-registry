# Cod3x — debt totalSupply is scaled by the liquidity index

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/arithmetic/decimal-mismatch

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Cod3x Lend |
| **Finding** | Spearbit, AuditVault 49178 |
| **Vulnerable code** | `ATokenERC6909.totalSupply` |
| **Harm** | Reported debt is 100e18. Real debt is 200e18. Withdraw pays 50e18 and leaves 100e18 of collateral against 200e18 of debt. |
| **Chain** | local synthetic |

## TL;DR

`totalSupply` rayMuls every id by `getReserveNormalizedIncome`. A debt id has to use `getReserveNormalizedVariableDebt`. Scaled debt is 100e18. The liquidity index is 1e27, so the reported supply is 100e18. The variable borrow index is 2e27, so the real debt is 200e18. Withdraw checks `collateral - amount >= reported`. With 150e18 of collateral that check allows a 50e18 withdrawal. The position left behind has 100e18 of collateral against 200e18 of debt. The control uses the borrow index, reports 200e18, and the same withdrawal reverts.

## The vulnerable code

```solidity
uint256 currentSupplyScaled = super.totalSupply(id);
if (currentSupplyScaled == 0) {
    return 0;
}
// @> VULN: debt ids are scaled by the liquidity index, not the borrow index
return currentSupplyScaled.rayMul(POOL.getReserveNormalizedIncome(_underlyingAssetAddresses[id]));
```

The fix selects the index:

```solidity
uint256 index = isDebtToken(id)
    ? POOL.getReserveNormalizedVariableDebt(_underlyingAssetAddresses[id])
    : POOL.getReserveNormalizedIncome(_underlyingAssetAddresses[id]);
return currentSupplyScaled.rayMul(index);
```

## Root cause

The function assumes every id is an aToken. Debt tokens accrue with the variable borrow index, which is higher than the liquidity index here. Callers that trust `totalSupply` — a health check, a liquidation, or an interest-rate read — see a debt that is too small.

## Preconditions

Debt id 1 has scaled supply 100e18. `getReserveNormalizedIncome` returns 1e27. `getReserveNormalizedVariableDebt` returns 2e27. The market holds 150e18 of collateral. The withdraw amount is 50e18. No timestamp warp.

## Attack walkthrough

1. 150e18 of collateral is minted onto the market.
2. `totalSupply(1)` returns `100e18 * 1e27 / 1e27 = 100e18`.
3. `realDebt(1)` returns `100e18 * 2e27 / 1e27 = 200e18`.
4. `withdraw(50e18)` reads the reported 100e18. `150e18 - 50e18 >= 100e18` passes.
5. The market transfers 50e18 to the borrower. 100e18 of collateral remains.
6. 100e18 is less than the real debt of 200e18.

The control's `totalSupply` returns 200e18. `150e18 - 50e18 >= 200e18` fails. The withdrawal reverts, `paid` stays 0, and the market still holds 150e18.

## Diagrams

```mermaid
flowchart TD
    A["Scaled debt is 100e18 and collateral is 150e18"] --> B["Liquidity index is 1e27 and borrow index is 2e27"]
    B --> C["VULN: totalSupply rayMuls by the liquidity index"]
    C --> D["Reported debt is 100e18 and real debt is 200e18"]
    D --> E["withdraw 50e18 passes 100e18 minus 50e18 against 100e18"]
    E --> F["Borrower receives 50e18 and 100e18 is left against 200e18"]
```

## Impact

The borrower receives 50e18 of collateral that the real debt does not support. The market is left with 100e18 against 200e18 of debt, short by 100e18. The same withdrawal on the borrow index pays 0 and leaves the 150e18 collateral in place. The reported supply is wrong by 100e18, which is 200e18 - 100e18.

## Remediation

If the id is a debt token, rayMul by `getReserveNormalizedVariableDebt`. Otherwise keep `getReserveNormalizedIncome`. That is the check added in commit `f8cd1275`.

## Fix

**Scale debt ids by the variable borrow index in totalSupply.** `totalSupply` now branches on
`isDebtToken(id)`: a debt id is rayMul'd by `getReserveNormalizedVariableDebt`, an aToken id still
by `getReserveNormalizedIncome`. The patch also adds the `isDebtToken` helper, which the model did
not have. Storage layout and the existing functions are unchanged. This is the fix Cod3x shipped
in commit [`f8cd1275`](https://github.com/Astera-Finance/astera/commit/f8cd1275b4764da728e040ed9dcfb0bcf314b332).

```diff
         if (currentSupplyScaled == 0) {
             return 0;
         }
-        // @> VULN: debt ids are scaled by the liquidity index, not the borrow index
-        return currentSupplyScaled.rayMul(POOL.getReserveNormalizedIncome(_underlyingAssetAddresses[id]));
-        // FIX: POOL.getReserveNormalizedVariableDebt(_underlyingAssetAddresses[id])
+        // FIX: debt ids are scaled by the variable borrow index, aToken ids by the liquidity index
+        if (isDebtToken(id)) {
+            return currentSupplyScaled.rayMul(POOL.getReserveNormalizedVariableDebt(_underlyingAssetAddresses[id]));
+        } else {
+            return currentSupplyScaled.rayMul(POOL.getReserveNormalizedIncome(_underlyingAssetAddresses[id]));
+        }
     }
 
     function realDebt(uint256 id) public view returns (uint256) {
         return super.totalSupply(id).rayMul(POOL.getReserveNormalizedVariableDebt(_underlyingAssetAddresses[id]));
     }
+
+    // FIX: tells debt ids from aToken ids (Cod3x: id >= DEBT_TOKEN_ADDRESSABLE_ID)
+    function isDebtToken(uint256 id) public pure returns (bool) {
+        return id == DEBT_ID;
+    }
 }
```

**Why it stops the exploit.** The harm comes from the under-reported debt: `totalSupply(1)`
returned 100e18 while the real debt is 200e18, so the market's check `150e18 - 50e18 >= 100e18`
passed and paid out 50e18. With the fix, `totalSupply(1)` returns 200e18, the same as `realDebt(1)`.
The run's check that it read the short 100e18 reverts with `reported 100e18`, and the run is
rolled back before `withdraw`: the borrower gets 0 and the market keeps 150e18. On the same
state, the market's own check `150e18 - 50e18 >= 200e18` fails and the 50e18 withdraw reverts
with `hf`.

**Provenance.** Cod3x Lend (now Astera) fixed the finding in commit
[`f8cd1275`](https://github.com/Astera-Finance/astera/commit/f8cd1275b4764da728e040ed9dcfb0bcf314b332)
("Fix of AToken6909.totalSupply()"), and Spearbit verified it. The commit adds an if/else on
`isDebtToken(id)` with the same two index calls, which is also Spearbit's recommendation. The real
contract already had `isDebtToken`, which returns `id >= DEBT_TOKEN_ADDRESSABLE_ID`. The model has
a single debt id and no such helper, so the patch adds `isDebtToken` as `id == DEBT_ID`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity.sol](patch/src/test/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity.sol);
[test/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity_patch.sol](test/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_uses_liquidity_index` (control, original code) | PASS: reported 100e18, real debt 200e18, 50e18 paid, 100e18 left |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reported 100e18`; 0 paid, market collateral 150e18; `totalSupply(1)` = 200e18; the 50e18 withdraw reverts with `hf` |
| `test_patched_totalSupplyPicksIndexById` (functionality) | PASS: aToken id 100e18 (liquidity index), debt id 200e18 (borrow index), empty id 0 |
| `test_patched_safeWithdrawStillPays` (functionality) | PASS: with 250e18 of collateral the 50e18 withdraw checks 200e18 of debt and pays 50e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed aToken. "Go to the fix" stops on the debt branch, where the 100e18 of
scaled debt is multiplied by the 2e27 borrow index.

## How to reproduce

```bash
cd 49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Cod3x-Spearbit-Security-Review-December-2024.pdf
- Vulnerable function: `ATokenERC6909.sol` `totalSupply` around lines 615-625, as quoted in the finding. Fixed in commit `f8cd1275`.
