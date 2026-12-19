# Tapioca DAO — Market solvency multiplies share before toAmount

> **Vulnerability classes:** vuln/liquidation-logic · vuln/data-corruption · vuln/oracle-manipulation-resistance

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.sol](test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — dust collateral share (0 amount) falsely solvent → unbacked borrow; liquidations under-size |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `Market._isSolvent` / `_computeMaxBorrowableAmount` / `SGLLiquidation._computeAssetAmountToSolvency` |
| **Bug class** | Share→amount conversion order error |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27535 · reporter **zzzitron** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.md) |
| **Status** | Confirmed by Tapioca |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Solvency multiplies `userCollateralShare` by rate factors *before* `yieldBox.toAmount`.
2. Dust shares that convert to 0 amount inflate into non-zero collateral value.
3. User borrows against zero real collateral; same bug under-liquidates SGL.

## The vulnerable code

```solidity
return yieldBox.toAmount(
    collateralId,
    // @> VULN: scale share before toAmount
    collateralShare * (EXCHANGE_RATE_PRECISION / FEE_PRECISION) * collateralizationRate,
    false
) >= ...;
```

**Fix:** `toAmount(share)` first, then apply exchange/collat rates (as BigBang liquidation does).

## Root cause

Share scaling and amount conversion are non-commutative under integer division; pre-scaling bypasses rounding-to-zero.

## Attack walkthrough

1. Add collateral share `1e8 - 1` → `toAmount` = 0.
2. Buggy solvency still allows borrow (e.g. 100 units).
3. Position is falsely solvent; protocol holds unbacked debt.

## Diagrams

```mermaid
flowchart TD
  A["dust share = 1e8 - 1"] --> B["correct toAmount = 0"]
  A --> C["buggy: share * rates then toAmount"]
  C --> D["inflated collateral value"]
  D --> E["borrow succeeds unbacked"]
```

## Impact

Unbacked borrowing and under-liquidation — direct protocol insolvency risk.

## Taxonomy

- genome: liquidation-logic, data-corruption/price-manipulation, liquidation-underwater, oracle-manipulation-resistance
- sector: governance, lending, token
- severity: high
- platform: code4rena

## Fix

**Convert the collateral share to an amount before applying rates.** `_isSolvent` calls `yieldBox.toAmount` on the raw `userCollateralShare`, then multiplies that amount by `(EXCHANGE_RATE_PRECISION / FEE_PRECISION) * collateralizationRate`. The comparison, the storage layout and the external interface are unchanged. Only this reduction's `_isSolvent` is patched; the PoC does not include `_computeMaxBorrowableAmount` or `SGLLiquidation`.

```diff
     function _isSolvent(address user, uint256 _exchangeRate) internal view returns (bool) {
         if (userBorrowPart[user] == 0) return true;
-        // Collateral side (BUGGY): scale share before toAmount.
-        uint256 collateralValue = yieldBox.toAmount(
-            collateralId,
-            // @> VULN: multiplies share by rate factors BEFORE toAmount,
-            // inflating dust shares into a non-zero amount (false solvency).
-            // FIX: toAmount(share) first, then apply exchange/collat rates
-            // (as BigBang._updateBorrowAndCollateralShare does).
-            userCollateralShare[user] *
-                (EXCHANGE_RATE_PRECISION / FEE_PRECISION) *
-                collateralizationRate,
-            false
-        );
+        // Amount first, then the rate factors (as BigBang does). Dust shares stay 0.
+        uint256 collateralAmount = yieldBox.toAmount(collateralId, userCollateralShare[user], false);
+        uint256 collateralValue =
+            collateralAmount * (EXCHANGE_RATE_PRECISION / FEE_PRECISION) * collateralizationRate;
         // Borrow side simplified: treat borrowPart as amount (elastic==base).
         uint256 borrowValue = (userBorrowPart[user] * _exchangeRate);
-        // Compare in consistent units: collateralValue already amount-scaled;
-        // report uses collateralAmountInAsset >= borrow elastic conversion.
-        // Simplified: solvent if inflated collateralValue / exchangeRate >= borrow.
+        // Solvent when collateralValue / exchangeRate covers the borrow.
         return (collateralValue / _exchangeRate) >= userBorrowPart[user];
     }
```

**Why it stops the exploit.** The attack posts share `1e8 - 1`. `toAmount` of that share is 0, but the old code multiplied the share by the rate factors first, so the same share looked like about 750 of collateral and `borrow(100)` succeeded. With the conversion first, the amount is 0, the rates multiply 0, and `0 >= 100` is false. `borrow` reverts with `insolvant`. After the revert `userBorrowPart` is 0 and the real collateral amount is still 0.

**Provenance.** This is the mitigation from Code4rena 2023-07-tapioca H-45 ([issue 915](https://github.com/code-423n4/2023-07-tapioca-findings/issues/915)), confirmed by 0xRektora: value the share the way `BigBang._updateBorrowAndCollateralShare` and `Market._computeMaxAndMinLTVInAsset` already do, `toAmount` first and the rates after. The issue links no fix commit, and the audit repo is no longer public, so the patch follows that recommendation. The rate factors themselves are the ones this `_isSolvent` already used.

**Verified with Foundry.** The patched copy is [patch/src/test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.sol](patch/src/test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.sol). [test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso_patch.sol](test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso_patch.sol) runs the same `Exploit` against it. The control is the PoC's own test.

```bash
cd 27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_dust_share_allows_unbacked_borrow` (control, original code) | PASS: `run()` borrows 100 against real collateral amount 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `insolvant`; borrow part 0, real collateral amount 0; a later `borrow` of 1 reverts the same way |
| `test_patched_honestCollateralStillBorrows` (functionality) | PASS: 1 amount unit (`1e8` shares) borrows 750; 2 units borrow 1500; one extra share stays amount 2 and does not raise the cap |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed market. "Go to the fix" stops on `toAmount` of the raw collateral share.

## Sources

- [AuditVault finding #27535](https://github.com/Auditware/AuditVault/blob/main/findings/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from Market.sol _isSolvent @ tapioca-bar-audit 2286f80
