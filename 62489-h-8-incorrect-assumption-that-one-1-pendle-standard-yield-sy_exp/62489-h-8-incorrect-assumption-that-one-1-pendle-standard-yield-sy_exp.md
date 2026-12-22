# Notional Exponent H-8: PendlePTOracle assumes 1 SY == 1 Yield Token → inflated PT price → bad debt

> **Vulnerability classes:** oracle price inflation · unit/denomination confusion (SY vs Yield Token) · collateral overvaluation
>
> **Reproduction:** a faithful minimal reproduction of `PendlePTOracle._getPTRate` /
> `_calculateBaseToQuote` (Sherlock `2025-06-notional-exponent`,
> `src/oracles/PendlePTOracle.sol` L61-89). The oracle math is reproduced **verbatim**
> (marked `@>`); the Pendle oracle, Chainlink feed, PT/asset tokens and a minimal
> collateral market are faithful minimal doubles. Local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy.md -->
<!-- date: 2025-06 -->

## Root cause

A Pendle PT (Principal Token) is priced by combining two rates:

```solidity
function _getPTRate() internal view returns (int256) {
    uint256 ptRate = useSyOracleRate ?
        PENDLE_ORACLE.getPtToSyRate(pendleMarket, twapDuration) :   // @> SY per PT
        PENDLE_ORACLE.getPtToAssetRate(pendleMarket, twapDuration);
    return ptRate.toInt();
}

function _calculateBaseToQuote() internal view returns (...) {
    (, baseToUSD, ...) = baseToUSDOracle.latestRoundData();         // USD per Yield Token
    // ...
    int256 ptRate = _getPTRate();
    answer = (ptRate * baseToUSD) / baseToUSDDecimals;             // @> (SY per PT) x (USD per Yield Token)
}
```

When `useSyOracleRate == true` (a supported, in-the-test-suite configuration), `ptRate`
is **SY tokens per PT**. It is then multiplied by `baseToUSD`, the Chainlink **USD price of
the Yield Token** — the only feed that exists, because no oracle prices Pendle SY directly.
The formula it computes is:

```
(USD per PT) = (SY per PT) × (USD per Yield Token)
```

This is dimensionally correct **only if 1 SY == 1 Yield Token**. That is the buried
assumption, and it does not hold: `SY.redeem` can withdraw from an external staking protocol
or perform swaps, losing value to slippage and fees, so **1 SY is worth less than 1 Yield
Token**. When 1 SY = 0.8 asset, `getPtToSyRate` returns 1.25 SY per PT — and the oracle reads
that 1.25 as *1.25 Yield Tokens per PT*, overstating the PT price by 25%.

## Why it's exploitable here

- **The overvaluation flows straight into borrowing power.** An inflated PT price makes PT
  collateral look worth more than it is. A borrower posting PT can draw more asset than the
  collateral can ever repay.
- **No feed prices SY, so the wrong rate can't self-correct.** The Yield-Token USD feed is
  the only one available; the code substitutes it for the (unpriceable) SY denomination.
- **The loss lands on suppliers as bad debt.** The over-borrowed portion is unbacked. When
  the position is liquidated, the recovered collateral (true value) is less than the debt —
  the shortfall is protocol insolvency the suppliers absorb.

In the PoC, 1 SY = 0.8 asset (25% inflation). A borrower posts 1,000 PT truly worth 1,000
asset, the inflated oracle values it at 1,250, the borrower draws **1,250**, and the **250**
shortfall is bad debt routed to the sink.

## Attack path

```mermaid
flowchart TD
  A["SY.redeem loses value to slippage/fees<br/>1 SY = 0.8 asset"] --> B["getPtToSyRate returns 1.25 SY per PT"]
  B --> C["Oracle: answer = 1.25 (SY/PT) x baseToUSD (USD/YieldToken)"]
  C --> D["PT priced at $1.25 instead of $1.00 (25% inflated)"]
  D --> E["Borrower posts 1,000 PT (worth 1,000)"]
  E --> F["Inflated oracle allows borrowing 1,250"]
  F --> G["250 unbacked → bad debt suppliers absorb"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `PendlePTOracle`:

1. **Line 104** — `require(baseToUSD > 0, ...)`: the Chainlink USD price of the *Yield Token*
   is read (no feed prices SY directly).
2. **Line 97** (root cause) — `getPtToSyRate(pendleMarket, twapDuration)`: with
   `useSyOracleRate = true`, the oracle takes 1.25 **SY** per PT and treats it as 1.25
   **Yield Tokens** per PT — a 25% overstatement.
3. **Line 107** — `answer = (ptRate * baseToUSD) / baseToUSDDecimals`: the inflated $1.25 PT
   price is produced; downstream, 1,000 PT is valued at 1,250, the borrower over-draws, and
   250 becomes bad debt.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-oracle control):

```bash
cd 62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy_exp
forge test -vv
```

Expected: `test_exploit_inflatedOracle_enablesBadDebt` PASS (the inflated oracle lets the
borrower draw 1,250 against PT worth 1,000; 250 asset of bad debt is routed to the sink) and
`test_control_fixedOracle_returnsTruePrice` PASS (the buggy SY-rate oracle answers 1.25e18
while the fixed asset-rate oracle answers 1.00e18 — the fix removes the 25% inflation). The
browser EVM Playground is served at
`/hacks/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy/`.

## Remediation

Do not assume 1 SY == 1 Yield Token. Either use `getPtToAssetRate` (asset-per-PT, which
already reflects the real SY→asset redemption value) as the PT rate, or convert the SY rate
to the asset denomination using the SY's true exchange rate (`SY.previewRedeem` / the SY↔asset
rate) before multiplying by the Yield-Token USD feed:

```solidity
// use the asset-denominated PT rate directly
int256 ptRate = PENDLE_ORACLE.getPtToAssetRate(pendleMarket, twapDuration).toInt();
answer = (ptRate * baseToUSD) / baseToUSDDecimals;
```

## Fix

**Price PT with the asset-per-PT rate, never the SY-per-PT rate.** `_getPTRate()` now always
returns `getPtToAssetRate`, the rate in the asset that the Chainlink feed prices, so the oracle
no longer treats 1 SY as 1 Yield Token. The `useSyOracleRate` flag, the constructor, the storage
and the external interface are unchanged; the flag is simply no longer read.

```diff
     function _getPTRate() internal view returns (int256) {
-        uint256 ptRate = useSyOracleRate
-            ? PENDLE_ORACLE.getPtToSyRate(pendleMarket, twapDuration) // @> SY-per-PT used as if YieldToken-per-PT
-            : PENDLE_ORACLE.getPtToAssetRate(pendleMarket, twapDuration);
+        // FIX: no feed prices SY and 1 SY can redeem for less than 1 Yield Token, so never use
+        // getPtToSyRate here: always take the asset-per-PT rate, the unit baseToUSD prices.
+        uint256 ptRate = PENDLE_ORACLE.getPtToAssetRate(pendleMarket, twapDuration);
         return int256(ptRate);
     }
 
     function _calculateBaseToQuote() internal view returns (int256 answer) {
         (, int256 baseToUSD,,,) = baseToUSDOracle.latestRoundData();
         require(baseToUSD > 0, "Chainlink Rate Error");
         int256 ptRate = _getPTRate();
-        // @> answer treats SY-per-PT as YieldToken-per-PT → inflated when 1 SY < 1 YieldToken
+        // ptRate is asset per PT, the same unit baseToUSD prices, so the product is USD per PT
         answer = (ptRate * baseToUSD) / baseToUSDDecimals;
     }
```

**Why it stops the exploit.** The attack relies on the oracle reading 1.25 SY per PT as 1.25
Yield Tokens per PT. With the fix the same oracle, still deployed with `useSyOracleRate = true`,
takes 1.00 asset per PT, so 1000 PT is valued at 1000 instead of 1250. The borrower can draw
only 1000 asset, exactly what the collateral is worth, and the bad debt is 0 instead of 250.

**Provenance.** The finding ([Sherlock issue #689](https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/689))
gives no mitigation, and Notional disputed it as Won't Fix: the team said it would manage the
risk through parameter choice (always redeem SY to its matching token and check each SY's
redemption before listing a vault), not code. No code fix was shipped, so this patch is ours.
It removes the named cause by pricing PT only in the SY's asset, the remedy the Remediation
section above and the PoC's own `PendlePTOracleFixed` control use. Converting the SY rate with
the SY's real exchange rate would also work, but the PoC's Pendle double exposes no such rate.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy.sol](patch/src/test/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy.sol);
[test/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy_patch.sol](test/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflatedOracle_enablesBadDebt` (control, original code) | PASS: borrow limit 1250 against PT worth 1000, 250 bad debt |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: borrow limit 1000, debt 1000 fully backed, 0 bad debt |
| `test_patched_oraclePricesPtAndMarketLends` (functionality) | PASS: PT priced at 0.97 asset x $2 = $1.94 with the flag on or off; 100 PT backs a 194 borrow and not 1 more |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the line that now reads the
asset-per-PT rate.

## References

- Sherlock 2025-06-notional-exponent, issue #689: https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/689
- Vulnerable code: https://github.com/sherlock-audit/2025-06-notional-exponent/blob/main/notional-v4/src/oracles/PendlePTOracle.sol#L61-L89
- Pendle `IStandardizedYield.redeem` (slippage/`minTokenOut`): https://github.com/pendle-finance/pendle-core-v2-public/blob/46d13ce4168e8c5ad9e5641dd6380fea69e48490/contracts/interfaces/IStandardizedYield.sol#L87
