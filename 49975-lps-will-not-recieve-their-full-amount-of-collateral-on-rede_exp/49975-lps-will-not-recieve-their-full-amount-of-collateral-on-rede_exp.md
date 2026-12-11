# Zaros: adding 10 to the 12 to index supply freezes 1800 collateral on redeem

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1800 collateral locked in the router. Redeem quotes about 3.59e28 and reverts |
| **Vulnerable contract** | `VaultRouterBranch.getIndexTokenSwapRate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Denominator adds `10**decimalOffset` instead of multiplying total supply by it |

## TL;DR

The index token has 6 decimals, so `decimalOffset` is 12. Redeem divides by `totalSupply + 10**12` instead of `totalSupply * 10**12`. With the report's numbers, 20e18 shares against 1320e6 supply and 1800e18 assets quote about 3.59e28. The router only holds 1800e18, the transfer reverts, and the LP receives nothing. Multiplying supply by `10**12` quotes 27.2727e18, which the router pays.

## Background

CodeHawks Zaros Part 2, January 2025. `VaultRouterBranch.getIndexTokenSwapRate` is the redeem preview. The report's example is `sharesIn = 20e18`, `totalSupply = 1320e6`, `totalAssets = 1800e18`.

## The vulnerable code

```solidity
uint8 decimalOffset = SYSTEM_DECIMALS - indexToken.decimals();
uint256 totalAssetsMinusVaultDebt = collateral.balanceOf(address(this));
// @> VULN: totalSupply is added to 10**decimalOffset instead of multiplied, so the redeem quote is not 18-decimal collateral
previewAssetsOut = sharesIn * totalAssetsMinusVaultDebt / (indexToken.totalSupply() + 10 ** uint256(decimalOffset));
```

`20e18 * 1800e18 / (1320e6 + 1e12)` is `35952542643710302400830903207`. The scaled denominator `1320e6 * 1e12` produces `27272727272727272727`.

## Root cause

The offset is added to a raw 6-decimal supply. It was meant to scale that supply up to 18 decimals. The quote is then far larger than the collateral the vault holds, so the payout transfer cannot succeed.

## Preconditions

- Index decimals are 6. System decimals are 18. Supply is 1320e6.
- The router holds 1800e18 collateral.
- The LP redeems 20e18 shares, the input from the report.

## Attack walkthrough

1. 1800 collateral is minted into the router.
2. `getIndexTokenSwapRate(20e18)` returns the oversized quote.
3. The fair scaled quote is 27.2727e18, which fits in the vault.
4. `redeem` tries to transfer the oversized quote and reverts.
5. The router still holds 1800. The LP balance is 0.
6. The control router multiplies supply by `10**12`, pays 27.2727e18, and leaves the rest.

## Diagrams

```mermaid
flowchart TD
    A["Index supply is 1320e6 and assets are 1800e18"] --> B["LP redeems 20e18 shares"]
    B --> C["VULN divides by supply plus 10 to the 12"]
    C --> D["Quote is about 3.59e28"]
    D --> E["Transfer reverts and 1800 stays in the router"]
    B --> F["Control multiplies supply by 10 to the 12"]
    F --> G["Control pays 27.27 collateral"]
```

## Impact

The LP cannot redeem. All 1800 collateral stays in the router. Any redeem whose quote exceeds the balance reverts the same way, so the collateral is frozen until the denominator is scaled.

## Remediation

Divide by `totalSupply * 10**decimalOffset`, which is the change in the report. Apply the same change to `getVaultAssetSwapRate`.

## Fix

**Scale the index supply to 18 decimals in the redeem quote.** The denominator of
`getIndexTokenSwapRate` multiplies `totalSupply()` by `10 ** decimalOffset` instead of adding the
two. That is the only change: the storage layout, the interface and `redeem` are as before.

```diff
     function getIndexTokenSwapRate(uint256 sharesIn) public view returns (uint256 previewAssetsOut) {
         uint8 decimalOffset = SYSTEM_DECIMALS - indexToken.decimals();
         uint256 totalAssetsMinusVaultDebt = collateral.balanceOf(address(this));
-        // @> VULN: totalSupply is added to 10**decimalOffset instead of multiplied, so the redeem quote is not 18-decimal collateral
-        previewAssetsOut = sharesIn * totalAssetsMinusVaultDebt / (indexToken.totalSupply() + 10 ** uint256(decimalOffset));
+        // FIX: scale the 6-decimal supply up to 18 decimals (multiply by 10**decimalOffset) instead of adding the offset
+        previewAssetsOut = sharesIn * totalAssetsMinusVaultDebt / (indexToken.totalSupply() * 10 ** uint256(decimalOffset));
     }
```

**Why it stops the exploit.** The harm comes from the oversized quote: `20e18 * 1800e18 / (1320e6 + 1e12)`
is about 3.59e28, more than the 1800e18 the router holds, so `redeem` reverts and the collateral
stays frozen. With the fix the denominator is `1320e6 * 1e12 = 1320e18` and the quote is
`27272727272727272727` (27.27 collateral). The run's check that the quote exceeds the vault
(`require(quoted > VAULT_ASSETS)`) reverts with `quote exceeds the vault` and the whole run is rolled
back. On the same state (1800 collateral in the router) a redeem of 20e18 shares now pays the LP
27.27 and leaves 1772.73 in the router for the other LPs.

**Provenance.** The report's recommendation: multiply the index token's total supply by
`10 ** decimalOffset` in `getIndexTokenSwapRate` and `getVaultAssetSwapRate`. The finding links no
fix commit, and no public post-contest Zaros repository with this code was found (the contest repo
[Cyfrin/2025-01-zaros-part-2](https://github.com/Cyfrin/2025-01-zaros-part-2) still adds the offset).
The PoC's router models only `getIndexTokenSwapRate`, so the patch changes that one denominator; it is
the same change as the PoC's own `VaultRouterBranchFixed` control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede.sol](patch/src/test/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede.sol);
[test/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede_patch.sol](test/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeem_reverts_and_locks_collateral` (control, original code) | PASS: quote above 1800e18, redeem reverts, 1800 collateral stays in the router |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `quote exceeds the vault`; on the same state the quote is 27272727272727272727, the LP is paid it and 1772.73 stays in the router |
| `test_patched_redeemPaysProRataShare` (functionality) | PASS: the full 1320e18 shares quote all 1800 collateral, half quotes 900; successive redeems pay 900 and 225 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the denominator that now multiplies the
supply by `10**12`.

## How to reproduce

```bash
cd 49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede_exp
forge test -vv
```

`test_exploit_redeem_reverts_and_locks_collateral` asserts the revert and a balance of 1800. `test_control_scaled_supply_pays_fair_collateral` asserts a payout of `27272727272727272727`. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede.md
- Contest: https://codehawks.cyfrin.io/c/2025-01-zaros-part-2
