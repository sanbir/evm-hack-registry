# SecuritizeVault: share tokens are minted in the wrong decimals

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 assets are booked as 1e9 shares on an 18-decimal token. An integrator prices them at 1e9 wei |
| **Vulnerable contract** | `SecuritizeVault._convertToShares` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2024-12 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Share amount returned in liquidation-token decimals |

## TL;DR

`decimals()` stays 18, the ERC-4626 default for the asset. `_convertToShares` multiplies a 6-decimal NAV rate of 1e6 by the 18-decimal assets and divides by 1e18. A 1000 asset deposit mints 1,000,000,000 shares. An integrator that trusts `decimals()` prices that balance at 1e9 wei, while the vault holds 1000e18 assets.

## Background

Cyfrin's 17 December 2024 Securitize redeem-swap vault review, reported by Hans. The proof sets the NAV rate to 1e6 and deposits 1000e18. The log is `Share token decimals: 18` and `Share amount: 1000000000`. Securitize fixed it in commit 9788dec.

## The vulnerable code

```solidity
uint256 rate = nav.rate();
uint256 decimalsFactor = 10 ** decimals();
uint256 totalSharesAfterDeposit = rate * (totalAssets() + _assets) / decimalsFactor;
if (totalSharesAfterDeposit >= totalSupply) {
    return totalSharesAfterDeposit - totalSupply; // @> VULN: result is liquidation decimals, not share decimals
}
```

## Root cause

The rate is denominated in liquidation-token decimals. Dividing by the share token's 18 decimals does not convert the result back into share decimals. The return value is a 6-decimal quantity stored in an 18-decimal token.

## Preconditions

- External redemption is in use and the liquidation token has 6 decimals.
- `nav.rate()` is 1e6, meaning 1.0 in those decimals.
- The depositor supplies 1000e18 of the 18-decimal asset. Total supply starts at 0.

## Attack walkthrough

1. The NAV provider rate is set to 1e6.
2. 1000e18 assets are transferred into the vault.
3. `decimalsFactor` is 1e18.
4. `1e6 * 1000e18 / 1e18` is 1,000,000,000. That value is minted.
5. `balance * 1e18 / 10**decimals` is 1e9. The assets remain in the vault.

## Diagrams

```mermaid
flowchart TD
    A["NAV rate is 1e6"] --> B["User deposits 1000e18 assets"]
    B --> C["decimals factor is 1e18"]
    C --> D["VULN shares returned are 1e9"]
    D --> E["balanceOf is 1e9 on an 18 decimal token"]
    E --> F["Integrator prices the position at 1e9 wei"]
```

## Impact

The vault holds 1000e18 assets against a share balance of 1e9. Any 18-decimal integration prices the position 1e12 times too small. A conversion that treats 1e6 as the liquidation scale and then mints 18-decimal shares returns 1000e18 for the same deposit.

## Remediation

Return `_convertToShares` and `_convertToAssets` in share-token decimals, and name the decimal factors after the unit they scale. Overriding `decimals()` down to 6 avoids the mismatch but, as the report notes, loses precision elsewhere.

## Fix

**Scale share conversions by the NAV rate's decimals, not the share token's.** `_convertToShares`
divides `rate * (totalAssets() + _assets)` by the rate's own factor, 1e6 (the 6-decimal
liquidation token), instead of `10 ** decimals()`. `_convertToAssets` multiplies by the same
factor on the way back. `decimals()` stays 18; the storage layout and the interface are unchanged.

```diff
     function _convertToShares(uint256 _assets) internal view returns (uint256) {
         uint256 rate = nav.rate(); // D{liquidationToken}
-        uint256 decimalsFactor = 10 ** decimals(); // STORY3
-        uint256 totalSharesAfterDeposit = rate * (totalAssets() + _assets) / decimalsFactor; // STORY4
+        uint256 liquidationDecimalsFactor = 1e6; // FIX: the rate's scale (6-decimal liquidation token), not 10**decimals()
+        uint256 totalSharesAfterDeposit = rate * (totalAssets() + _assets) / liquidationDecimalsFactor; // D{share}
         if (totalSharesAfterDeposit >= totalSupply) {
-            return totalSharesAfterDeposit - totalSupply; // @> VULN: result is liquidation decimals, not share decimals
+            return totalSharesAfterDeposit - totalSupply; // in share decimals (18)
         }
         return 0;
     }
 
     function _convertToAssets(uint256 _shares) public view returns (uint256) {
         if (totalSupply == 0) return 0;
         uint256 rate = nav.rate();
-        uint256 decimalsFactor = 10 ** decimals();
-        uint256 byRate = _shares * decimalsFactor / rate;
+        uint256 liquidationDecimalsFactor = 1e6; // FIX: same scale on the way back
+        uint256 byRate = _shares * liquidationDecimalsFactor / rate; // D{asset}
         uint256 bySupply = _shares * totalAssets() / totalSupply;
         return byRate < bySupply ? byRate : bySupply;
     }
```

**Why it stops the exploit.** The harm is the share amount: `1e6 * 1000e18 / 1e18` mints
1,000,000,000 shares on a token that reports 18 decimals, so an integrator prices 1000 assets at
1e9 wei. With the fix the same deposit computes `1e6 * 1000e18 / 1e6` and mints 1000e18 shares,
which an 18-decimal integrator reads as 1000. The run's check that it got the dust amount
(`require(shares == 1_000_000_000)`) reverts with `shares`, the whole run is rolled back, no shares
are minted and the depositor keeps its 1000 assets. Depositing directly after the revert mints
1000e18 shares.

**Provenance.** This is Cyfrin's recommendation 2: return `_convertToShares` and `_convertToAssets`
in the share token's decimals and name the factors after the unit they scale. Securitize reports
the issue fixed in commit 9788dec, but that Bitbucket repository is private and Cyfrin's public
report for this engagement is a summary without finding detail, so the shipped code could not be
compared. In the general form the share amount is `rate * assets * 10**shareDecimals /
(10**assetDecimals * 10**liquidationDecimals)`; the share token keeps the asset's 18 decimals
(the ERC-4626 default), so that reduces to `rate * assets / 1e6`. The PoC's vault holds no
liquidation-token reference, so the patch uses the literal 1e6 the model already uses in
`convertToSharesFixed`; the real contract would read `10 ** liquidationToken.decimals()`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non.sol](patch/src/test/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non.sol);
[test/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non_patch.sol](test/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_1000_assets_mint_1e9_shares_priced_as_dust` (control, original code) | PASS: `decimals()` 18, 1000e18 assets mint 1,000,000,000 shares, priced at 1e9 wei |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `shares`; 0 shares minted, the depositor keeps 1000 assets; a direct 1000e18 deposit then mints 1000e18 shares |
| `test_patched_depositsMintShareDecimalsAndConvertBack` (functionality) | PASS: 1000 and 500 asset deposits at rate 1.0 mint 1000e18 and 500e18 shares and convert back 1:1; 100 assets at rate 1.05 mint 105e18 shares and convert back to 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the share formula that now divides by 1e6.

## How to reproduce

```bash
cd 64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non_exp
forge test -vv
```

`test_exploit_1000_assets_mint_1e9_shares_priced_as_dust` asserts 18 decimals, a 1e9 share balance, and a 1e12 underpricing. `test_control_fixed_conversion_mints_1000_whole_shares` asserts 1000e18 shares. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-12-17-cyfrin-securitize-redeem-swap-vault-nav-v2.0.md
- Fix commit: https://bitbucket.org/securitize_dev/bc-securitize-vault-sc/commits/9788decda7cdf9979179d4a1f19f0c6619ada46f
