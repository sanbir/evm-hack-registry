# Cryptex: unscaled interest underflows a 100 USDC withdrawal

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40211-calculating-interest-without-considering-the-collateral-deci.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 USDC stays in the vault. Withdrawal underflows |
| **Vulnerable contract** | `Vault.outstandingInterestOf` / `Vault.collateralOf` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | 18-decimal TCAP interest is charged against 6-decimal collateral |

## TL;DR

`outstandingInterestOf` returns `interest * tcapPrice / collateralPrice` and never scales to the collateral's 6 decimals. Stored interest of 0.1 TCAP is `0.1e18`. Both prices are `1e18`, so the quote is `0.1e18`. `collateralOf` subtracts that from a 100e6 USDC deposit and underflows, so withdraw reverts and the 100 USDC stays in the vault. Multiplying by `10**6` and dividing by `1e18` charges 0.1 USDC and pays 99.9 USDC back.

## Background

Cantina's September 2024 Cryptex review. The report's proof logged `outstandingInterest` as `0.1e18` when collateral was 6 decimals, then `collateralOf` panicked. Interest is already stored here. The conversion does not read the clock, so no time warp is used.

## The vulnerable code

```solidity
uint256 interestAmount = interestOf[_toMintId(user, pocketId)];
uint256 quoted = interestAmount * tcapLatestPrice() / latestPrice();
return quoted;
```

`collateralOf` then does:

```solidity
// @> VULN: TCAP interest is converted without collateral decimals, so 0.1e18 is charged instead of 0.1e6
return deposits[_toMintId(user, pocketId)] - outstandingInterestOf(user, pocketId);
```

`100e6 - 0.1e18` does not fit in a uint256 subtraction.

## Root cause

TCAP amounts are 18 decimals and this collateral is 6. The price ratio is 1, so the decimal gap is left in the interest charge.

## Preconditions

- Collateral decimals are 6. The pocket deposit is 100e6.
- Accrued interest is 0.1e18. TCAP price and collateral price are both 1e18.
- The user calls withdraw.

## Attack walkthrough

1. `outstandingInterestOf` returns `0.1e18`.
2. That quote is larger than the 100 USDC deposit.
3. `withdraw` calls `collateralOf`. The subtraction underflows and the call reverts.
4. The vault still holds 100e6. The user holds 0.
5. The control charges `0.1e18 * 10**6 / 10**18 = 0.1e6` and pays `100e6 - 0.1e6`.

## Diagrams

```mermaid
flowchart TD
    A["Pocket holds 100 USDC and 0.1 TCAP of interest"] --> B["outstandingInterestOf multiplies prices only"]
    B --> C["Quote is 0.1e18 instead of 0.1e6"]
    C --> D["VULN collateralOf subtracts the quote from 100e6"]
    D --> E["Withdraw underflows and 100 USDC stays locked"]
    B --> F["Control scales by 10 to the 6"]
    F --> G["Control pays 99.9 USDC"]
```

## Impact

The borrower cannot withdraw the 100 USDC. Any pocket whose unscaled interest exceeds the 6-decimal deposit reverts the same way. The interest that should have been taken is 0.1 USDC, not 0.1e18.

## Remediation

Return `interestAmount * tcapPrice * 10**assetDecimals / collateralPrice / 10**18`, with `assetDecimals` equal to 6 for this collateral.

## Fix

**Scale the interest quote to the collateral's decimals.** In `outstandingInterestOf` the
price-converted TCAP interest is multiplied by `10 ** assetDecimals` and divided by `10 ** 18`,
so the quote is in collateral units. Nothing else changes: the storage layout, the interface and
`collateralOf`/`withdraw` are as before (only the `VULN` comment above the subtraction is
reworded). This is the formula Cryptex shipped in
[tcapv2.0 PR 9](https://github.com/cryptexfinance/tcapv2.0/pull/9).

```diff
     function outstandingInterestOf(address user, uint96 pocketId) public view returns (uint256) {
         uint256 interestAmount = interestOf[_toMintId(user, pocketId)];
-        uint256 quoted = interestAmount * tcapLatestPrice() / latestPrice();
+        uint256 quoted = interestAmount * tcapLatestPrice() / latestPrice() * 10 ** assetDecimals / 10 ** 18; // FIX: scale 18-decimal TCAP to collateral decimals
         return quoted;
     }
```

**Why it stops the exploit.** The harm is a quote of 0.1e18 against a 100e6 deposit, which
makes `collateralOf` underflow and locks the 100 USDC. With the fix the same 0.1 TCAP of
interest is quoted as `0.1e18 * 1e18 / 1e18 * 10 ** 6 / 10 ** 18 = 0.1e6` (0.1 USDC). The run's
check that it got the raw 0.1e18 (`require(quotedInterest == INTEREST)`) reverts with
`quotes 0.1e18` and the run is rolled back. On the same pocket `collateralOf` returns 99.9e6 and
`withdraw` pays the borrower 99.9 USDC; the vault keeps 0.1 USDC of interest.

**Provenance.** Cantina recommended
`interestAmount * TCAPV2.latestPrice() * 10 ** assetDecimals / latestPrice() / 10 ** 18`.
Cryptex's fix in [PR 9](https://github.com/cryptexfinance/tcapv2.0/pull/9) (merged 2024-09-23)
orders it as `interestAmount * TCAPV2.latestPrice() / latestPrice() * 10 ** COLLATERAL_DECIMALS / 10 ** Constants.TCAP_DECIMALS`,
which is still the formula on `main`. The patch uses the shipped order, with the PoC Vault's
`assetDecimals` constant (6) for `COLLATERAL_DECIMALS` and 18 for the TCAP decimals.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40211-calculating-interest-without-considering-the-collateral-deci.sol](patch/src/test/40211-calculating-interest-without-considering-the-collateral-deci.sol);
[test/40211-calculating-interest-without-considering-the-collateral-deci_patch.sol](test/40211-calculating-interest-without-considering-the-collateral-deci_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_interest_scale_locks_usdc` (control, original code) | PASS: quote 0.1e18, withdraw reverts, 100e6 USDC stays in the vault |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `quotes 0.1e18`; quote is 0.1e6, `collateralOf` 99.9e6, `withdraw` pays 99,900,000 and the vault keeps 100,000 |
| `test_patched_interestScaledToCollateralDecimals` (functionality) | PASS: zero interest pays the full 100e6; 1 TCAP of interest is charged as 1e6 and a 500e6 pocket pays 499e6 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops where `outstandingInterestOf` returns the
scaled 0.1e6 quote (the compiler folds line 61's constant arithmetic into code mapped elsewhere,
so the stop is on the function's return).

## How to reproduce

```bash
cd 40211-calculating-interest-without-considering-the-collateral-deci_exp
forge test -vv
```

`test_exploit_interest_scale_locks_usdc` asserts a `0.1e18` quote, a reverting withdraw, and 100e6 still in the vault. `test_control_scaled_interest_releases_usdc` asserts a `0.1e6` charge and a payout of `99900000`. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40211-calculating-interest-without-considering-the-collateral-deci.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_cryptex_sep2024.pdf
