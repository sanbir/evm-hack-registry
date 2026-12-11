# Notional PendlePTOracle — a 6-decimal PT is priced with an 18-decimal rate

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl.md -->
<!-- date: 2024-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Notional Leveraged Vaults (Pendle PT) |
| **Finding** | Sherlock 2024-06 H-9, AuditVault 35122 |
| **Vulnerable code** | `PendlePTOracle` decimal conversion and `_calculateBaseToQuote` |
| **Harm** | 1 PT-fUSDC borrows `978105526311722494` USDC units instead of `978105` |
| **Chain** | local synthetic (audited Ethereum oracle) |

## TL;DR

`PendlePTOracle` stores `ptDecimals = 10**pt.decimals()` and then computes

`answer = (ptRate * baseToUSD * rateDecimals) / (baseToUSDDecimals * ptDecimals)`.

Pendle's `getPtToAssetRate` is always 18 decimals (`rateDecimals = 10**18`). PT-fUSDC has 6 decimals, so the divisor is `1e6` instead of `1e18`. With the report's feeds the oracle returns `978105526311722494560258400000` instead of `978105526311722494`. A vault that trusts that 18-decimal USD answer lends about `1e12` times too much USDC against one PT.

## The vulnerable code

The constructor writes the scales with the audited conversion. `_ptDecimals` is 6 for PT-fUSDC, so `ptDecimals` becomes `1e6`. `rateDecimals` stays `10**18`.

```solidity
baseToUSDDecimals = int256(10**_baseDecimals);
ptDecimals = int256(10**_ptDecimals);
```

The price uses those scales. `ptRate` here is `978197897539187120` and `baseToUSD` is `99990557`.

```solidity
int256 ptRate = expiry <= block.timestamp ? ptDecimals : _getPTRate();
// @> VULN: ptRate is 18 decimals; dividing by ptDecimals (10**pt decimals) inflates the price.
answer = (ptRate * baseToUSD * rateDecimals) / (baseToUSDDecimals * ptDecimals);
```

Fair form, which the control uses. The divisor is `10**18`, the Pendle rate scale, not `10**ptDecimals`:

```solidity
int256 rateScale = int256(10**18);
answer = (ptRate * baseToUSD * rateScale) / (baseToUSDDecimals * rateScale);
```

That is the same as dividing by `rateDecimals` and cancels the extra `* rateDecimals`. The later Notional oracle dropped both factors and returns `(ptRate * baseToUSD) / baseToUSDDecimals`.

## Root cause

The formula treats Pendle's PT rate as if it were denominated in the PT token's decimals. `getPtToAssetRate` is a fixed 18-decimal rate: `978197897539187120 / 1e18` is about 0.978 asset per PT. Dividing by `10**6` instead of `10**18` multiplies the quoted USD price by `1e12`.

Integer evaluation of the report's inputs:

- buggy answer = `978105526311722494560258400000` (the report's `9.781055263e29`)
- fair answer = `978105526311722494` (about 0.978 USD in 18 decimals)
- `buggy / fair = 1e12` in integer division

The oracle's own `decimals` is 18, so a lender reads the buggy answer as roughly `9.78e11` dollars per PT.

## Preconditions

The PT token's decimals are not 18. The report uses PT-fUSDC 26DEC2024, which has 6 decimals, with `useSyOracleRate` false so the oracle calls `getPtToAssetRate`. The same shape applies to any PT whose decimals are not 18. No special role is required. One PT posted as collateral is enough.

## Attack walkthrough

1. The attacker deposits 1 PT-fUSDC (`1e6` raw units) in a leveraged vault that prices collateral with `PendlePTOracle`.
2. The oracle loads Chainlink fUSDC/USD `99990557` (8 decimals) and Pendle's 18-decimal rate `978197897539187120`.
3. The answer line divides by `ptDecimals` (`1e6`). The returned price is `978105526311722494560258400000`.
4. The vault converts that 18-decimal USD value into 6-decimal USDC and transfers `978105526311722494` units. The fair borrow is `978105` (0.978105 USDC).

The control oracle, given the same feeds and `int256(10**18)` as the rate scale, returns `978105526311722494`. `quoteBorrow` of that price for 1 PT is `978105`.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 1 PT-fUSDC, 6 decimals"] --> B["Pendle rate is 978197897539187120 in 18 decimals"]
    B --> C["Chainlink fUSDC answer is 99990557"]
    C --> D["VULN: divisor is ptDecimals 1e6 instead of 1e18"]
    D --> E["Oracle price is 978105526311722494560258400000"]
    E --> F["Fair price with scale 1e18 is 978105526311722494"]
    F --> G["Borrow 978105526311722494 USDC units instead of 978105"]
```

## Impact

The account's PT collateral is overvalued by about twelve orders of magnitude, so the borrower can draw `978105526311722494` USDC units against one PT whose fair value supports `978105`. That is unbacked borrowing from the vault. The same inflated answer would mark every position that uses this oracle.

## Remediation

Divide the PT rate by Pendle's rate decimals (`10**18`), not by `10**ptDecimals`. Equivalently, drop both the `* rateDecimals` and the `/ ptDecimals` factors and return `(ptRate * baseToUSD) / baseToUSDDecimals`.

## Fix

**Treat Pendle's PT rate as an 18-decimal rate, not in the PT token's decimals.** `_calculateBaseToQuote`
always reads Pendle's rate and returns `(ptRate * baseToUSD) / baseToUSDDecimals`, so the PT token's
decimals no longer enter the price. The post-expiry fallback to `ptDecimals` goes too: it put the PT
token's scale where an 18-decimal rate belongs. Nothing else changes (`ptDecimals` is still stored,
the interface is the same). This is the fix Notional shipped
([leveraged-vaults PR #97](https://github.com/notional-finance/leveraged-vaults/pull/97), simplified in
[commit 3c5e130](https://github.com/notional-finance/leveraged-vaults/commit/3c5e13050e6bc7d278b401118c03bfed3a787d87)).

```diff
-        // Past expiration, hardcode the PT oracle price to 1. It is no longer tradable and
-        // is worth 1 unit of the underlying SY at expiration.
-        int256 ptRate = expiry <= block.timestamp ? ptDecimals : _getPTRate();
+        // FIX: Pendle's oracle quotes the PT rate in 1e18 (rateDecimals), also past expiry,
+        // so the post-expiry fallback to ptDecimals (the PT token's scale) is dropped.
+        int256 ptRate = _getPTRate();
 
-        // @> VULN: ptRate is 18 decimals; dividing by ptDecimals (10**pt decimals) inflates the price.
-        answer = (ptRate * baseToUSD * rateDecimals) / (baseToUSDDecimals * ptDecimals);
-        // FIX: answer = (ptRate * baseToUSD * rateDecimals) / (baseToUSDDecimals * rateDecimals);
+        // FIX: ptRate is always returned in 1e18 decimals (rateDecimals)
+        answer = (ptRate * baseToUSD) / baseToUSDDecimals;
+        // (* rateDecimals / rateDecimals cancels out; no division by the PT token's decimals)
```

**Why it stops the exploit.** The over-borrow needs the oracle to divide the 18-decimal rate by
`ptDecimals` (`1e6`). With the fix only the 8-decimal Chainlink scale is divided out:
`978197897539187120 * 99990557 / 1e8 = 978105526311722494`, about 0.978 USD per PT. The vault's limit
for 1 PT is 978105 USDC units, so the exploit's `require(price == BUGGY_PRICE, "inflated price")`
fails and the whole run reverts: the vault keeps all `1e24` USDC units and the attacker keeps its PT.

**Provenance.** Notional's first fix (PR #97) divided by `rateDecimals` instead of `ptDecimals` and
called `_getPTRate()` unconditionally; the fix-review commit 3c5e130 cancelled the two `rateDecimals`
factors. The patch applies that final form. The comments are ours, and the lines are edited in place
so the rest of the file keeps its line numbers.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl.sol](patch/src/test/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl.sol);
[test/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl_patch.sol](test/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflated_price_overborrows` (control, original code) | PASS: price 978105526311722494560258400000, 978105526311722494 USDC units borrowed against 1 PT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated price`; vault keeps 1e24 USDC units, price 978105526311722494, fair borrow 978105 |
| `test_patched_honestBorrowGetsFairValue` (functionality) | PASS: deposit 1 PT-fUSDC, `borrowMax` pays 978105 USDC units |
| `test_patched_priceIndependentOfPtDecimals` (functionality) | PASS: a 6-decimal and an 18-decimal PT get the same price and the same borrow per whole PT |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the answer line, which now returns
978105526311722494.

## How to reproduce

```bash
cd 35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl.md
- Sherlock contest issue: https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging/issues/66
- Audited oracle at contest import `091206da03be1072f69c25fe4b2f5244653815fc` (private tree `9d0df3326f085e4f732e03fea65e0dee4b7dbf04`): https://github.com/sherlock-audit/2024-06-leveraged-vaults/blob/091206da03be1072f69c25fe4b2f5244653815fc/leveraged-vaults-private/contracts/oracles/PendlePTOracle.sol
