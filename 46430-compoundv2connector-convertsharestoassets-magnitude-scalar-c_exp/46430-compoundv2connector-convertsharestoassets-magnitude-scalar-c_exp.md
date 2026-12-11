# Balmy: cToken collateral is priced 1e10 too low and 1 DAI seizes 2e8 DAI

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Liquidator pays 1 DAI and receives 2e26 wei of DAI. Net gain is 1.99999999e8 DAI |
| **Vulnerable contract** | `CompoundV2Connector._convertSharesToAssets` |
| **Attacker EOA** | `0x0000000000000000000000000000000000046430` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Magnitude is `10 + decimals` instead of 18 |

## TL;DR

`_convertSharesToAssets` divides `shares * exchangeRateStored` by `10 ** (10 + underlyingDecimals)`. For DAI that denominator is `10**28`. The Compound exchange rate is already scaled so the true redeem value divides by `10**18`. The position is priced at `2e16` instead of `2e26`. A 1 DAI debt is above the buggy price, so `liquidate` repays 1 DAI and transfers the true `2e26` of collateral.

## Background

Cantina's November 2024 Balmy review, `CompoundV2Connector.sol` lines 378-383. The report's fork PoC on cDAI shows a computed redeem amount that is 10 digits below the DAI actually returned by `cToken.redeem`. cTokens have 8 decimals. The exchange-rate mantissa is `18 + underlyingDecimals - 8`, which is 28 for an 18-decimal underlying, and the share conversion must still divide by `10**18` after multiplying by that rate, not by `10**28`.

## The vulnerable code

```solidity
uint256 underlyingTokenDecimals = _max(assetDecimals, 8);
uint256 magnitude = (10 + underlyingTokenDecimals);
// @> VULN: magnitude is 10 + decimals (28 for DAI) instead of 18, so the cToken is worth 1e10 too little
return shares * exchangeRate / (10 ** magnitude);
```

With `shares = 1e16` and `exchangeRate = 2e28`, the function returns `2e16`. `shares * exchangeRate / 1e18` is `2e26`. The ratio is exactly `1e10`.

## Root cause

The magnitude adds a fixed 10 to the underlying decimals. That double-counts the 8 cToken decimals plus an extra 2. The division is too large by `10**10` for every 18-decimal underlying, which is the gap the cDAI fork PoC prints.

## Preconditions

- The connector's asset is DAI, 18 decimals, so `magnitude` is 28.
- The position holds `1e16` cTokens at exchange rate `2e28`. The connector's DAI balance is the true redeem value, `2e26`.
- Debt is 1 ether, which is greater than the buggy price `2e16` and far below the true value.

## Attack walkthrough

1. `run` asks `_convertSharesToAssets` for the position. The result is `2e16`.
2. `liquidate` requires `debt > priced`. 1 ether is greater than `2e16`, so the position is treated as underwater.
3. The attacker transfers 1 DAI into the connector.
4. The connector pays `cBalance * exchangeRate / 1e18`, which is `2e26` DAI.
5. The attacker's DAI balance is `2e26`. It started the call holding 1 DAI.

## Diagrams

```mermaid
flowchart TD
    A["1e16 cTokens at exchange rate 2e28"] --> B["VULN divides by 10 to the 28"]
    B --> C["Quoted collateral is 2e16"]
    C --> D["1 DAI of debt is treated as insolvent"]
    D --> E["Liquidator repays 1 DAI"]
    E --> F["Connector pays the true 2e26 DAI"]
    B --> G["Control divides by 10 to the 18"]
    G --> H["Control sees 2e26 of collateral and reverts the liquidation"]
```

## Impact

The liquidator spends 1 DAI and receives 200000000000000000000000000 wei. The net gain during `run` is 199999999000000000000000000 wei. That DAI was the collateral backing the position. The control uses magnitude 18, prices the same position at `2e26`, and `liquidate` reverts with `solvent`. The caller's 1 DAI is untouched.

## Remediation

Divide by `10**18`. The review's note is that cTokens have 8 decimals, so the extra `10 + decimals` term is the wrong scale. The same fix has to be applied anywhere `exchangeRateStored` is turned into an underlying amount.

## Fix

**Divide the cToken value by 1e18 instead of 10^(10 + decimals).** `_convertSharesToAssets` now
returns `shares * exchangeRate / 1e18`. The two lines that built the magnitude are gone (a comment
takes their place, so line numbers stay put). Nothing else changes: `liquidate`, the storage
layout, the constructor and the interface are as before; `_max` and `assetDecimals` stay, unused.
This is the divisor Balmy shipped in
[earn-periphery PR 101](https://github.com/Balmy-protocol/earn-periphery/pull/101).

```diff
     function _convertSharesToAssets(uint256 shares) public view returns (uint256) {
-        uint256 underlyingTokenDecimals = _max(assetDecimals, 8);
-        uint256 magnitude = (10 + underlyingTokenDecimals);
-        // @> VULN: magnitude is 10 + decimals (28 for DAI) instead of 18, so the cToken is worth 1e10 too little
-        return shares * exchangeRate / (10 ** magnitude);
+        // FIX: exchangeRate is the underlying per cToken scaled by 1e18, whatever the underlying's decimals
+        // (here 2e28: 2e10 DAI-wei per cToken-wei, times 1e18). Divide by 1e18, as Balmy's fix does,
+        // not by 10 ** (10 + decimals), which priced an 18-decimal underlying 1e10 too low.
+        return shares * exchangeRate / 1e18;
     }
```

**Why it stops the exploit.** The attack needs the position to look underwater: 1 DAI of debt above
a quoted collateral of 2e16. With the fix, 1e16 cTokens at 2e28 are quoted at
`1e16 * 2e28 / 1e18 = 2e26`, the DAI they really redeem for. `require(debt > priced)` fails and
`run()` reverts with `solvent`. The attacker keeps its 1 DAI, the connector keeps the 2e26 DAI of
collateral, and the position (1e16 cTokens, 1 DAI of debt) is untouched. For underlyings with 8 or
fewer decimals the old magnitude was already 18, so their prices do not change.

**Provenance.** Cantina's recommendation is to use `10 ** 18` as the magnitude. Balmy answered that
its fix for pending cToken interest also resolves this, and Cantina marked it Fixed. That fix,
[PR 101](https://github.com/Balmy-protocol/earn-periphery/pull/101) (merged 2024-11-21), replaces
the body with `shares.mulDiv(cToken().viewExchangeRate(), 1e18, rounding)` and does the same in
`_convertAssetsToShares`; `viewExchangeRate` (LibCompound) adds the interest accrued since the last
update. The patch adopts the part that addresses this finding, the 1e18 divisor. The PoC's model has
a fixed exchange rate and no interest accrual, and no `_convertAssetsToShares`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c.sol](patch/src/test/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c.sol);
[test/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c_patch.sol](test/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_undervalued_ctoken_is_liquidated_for_1_dai` (control, original code) | PASS: priced 2e16, seized 2e26, gain 2e26 - 1 DAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `solvent`; price 2e26; attacker keeps 1 DAI, connector keeps 2e26, debt and cBalance unchanged |
| `test_patched_pricingAndRealLiquidationWork` (functionality) | PASS: 2e26 for 18 decimals, 22000 for a 6-decimal underlying (same as before); a position with 3e26 debt is liquidated for its 2e26 collateral |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed connector. "Go to the fix" stops on the conversion that now divides by
1e18 and returns 2e26.

## How to reproduce

```bash
cd 46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c_exp
forge test -vv
```

`test_exploit_undervalued_ctoken_is_liquidated_for_1_dai` asserts the `1e10` gap and the DAI gain. `test_control_magnitude_18_is_not_liquidatable` expects `solvent`. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c.md
- Report: Cantina Balmy, November 2024, `CompoundV2Connector.sol` L378-L383
