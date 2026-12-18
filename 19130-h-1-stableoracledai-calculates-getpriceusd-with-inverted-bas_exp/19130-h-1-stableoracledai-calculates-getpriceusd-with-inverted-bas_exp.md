# USSD — StableOracleDAI averages DAI-per-ETH with ETH-per-DAI, so 1 DAI mints 799 units

> **Vulnerability classes:** vuln/oracle/wrong-feed · vuln/logic/price-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas_exp.sol](test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1 DAI is taken and the depositor is minted **799** units instead of **1,000,000** |
| **Protocol** | USSD `StableOracleDAI.getPriceUSD` |
| **Vulnerable code** | `(DAIWethPrice + uint256(price) * 1e10) / 2` |
| **Bug class** | Pool leg is DAI per WETH, Chainlink leg is DAI/ETH |
| **Finding** | Sherlock — USSD, May 2023 · H-1 · id 19130 |
| **Report** | [2023-05-USSD judging issue 102](https://github.com/sherlock-audit/2023-05-USSD-judging/issues/102) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas.md) |
| **Status** | The inverted base. Not the 19133 decimal-only case, where both feeds return 2e18. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`quoteSpecificPoolsWithTimePeriod(1 ether, WETH, DAI)` returns **2000e18**, the DAI you get for 1 WETH. Chainlink DAI/ETH returns **0.0005e18**, the ETH you get for 1 DAI. Those are reciprocals. The audited return averages them, after scaling the Chainlink print by `1e10`, and divides the ETH/USD price by that average.

`getPriceUSD` is **799680127948820** instead of **1e18**. `mintForToken` uses the real USSD formula, collateral price times amount, with USSD at 6 decimals. **1 DAI** mints **799** units. A price of $1 mints **1,000,000** units, which is 1.000000 USSD. The minter keeps the DAI.

Inverting the Chainlink print to DAI-per-ETH before the average returns exactly 1e18 and mints 1,000,000.

## The vulnerable code

```solidity
uint256 DAIWethPrice = DAIEthOracle.quoteSpecificPoolsWithTimePeriod(
    1000000000000000000,
    0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, // WETH
    0x6B175474E89094C44Da98b954EedeAC495271d0F, // DAI
    pools,
    600
);
(, int256 price,,,) = priceFeedDAIETH.latestRoundData();
// @> VULN: price is DAI/ETH; DAIWethPrice is DAI per WETH
return (wethPriceUSD * 1e18) / ((DAIWethPrice + uint256(price) * 1e10) / 2);
```

`mintForToken` then does `((assetPrice * amount) / 1e18) * 1e6 / 1e18`.

## Root cause

The pool call prices WETH in DAI. The Chainlink feed prices DAI in ETH. Adding them, even after the `1e10` scale the source applies to `price`, does not produce a DAI-per-ETH figure. The divisor is about 2.501e24 instead of 2000e18, so the USD price of DAI collapses from $1 to about 0.0008.

This is not finding 19133. That finding feeds both legs 2e18 and shows the `1e10` scale alone. Here the two legs point in opposite directions: 2000e18 and 0.0005e18.

## Preconditions

- ETH/USD is 2000e18.
- The WETH/DAI quote of 1 WETH is 2000e18 DAI.
- Chainlink DAI/ETH is 0.0005e18.
- The caller mints USSD against 1 DAI.

## Attack walkthrough

1. `getPriceUSD` reads 2000e18 from the pool and 0.0005e18 from Chainlink.
2. The return expression evaluates to 799680127948820.
3. The depositor approves 1 DAI and calls `mintForToken`.
4. USSD minted is 799.
5. The minter's DAI balance is 1e18. The fair mint is 1,000,000 units.

Control: invert the Chainlink value with `1e36 / ethPerDai` before averaging it with the pool quote. `getPriceUSD` is 1e18 and the mint is 1,000,000.

## Diagrams

```mermaid
flowchart TD
  A["Pool quotes 2000 DAI per 1 WETH"] --> B["Chainlink quotes 0.0005 ETH per 1 DAI"]
  B --> C["The return averages those two numbers"]
  C --> D["DAI price is 799680127948820 instead of 1e18"]
  D --> E["mintForToken on 1 DAI mints 799 units"]
  E --> F["Fair mint is 1000000 and the minter keeps the DAI"]
```

## Impact

The depositor gives up **1 DAI** and receives **799** USSD units instead of **1,000,000**. That is about 1,251 times too few. The minter keeps the DAI. Every mint that prices DAI through this oracle uses the same collapsed price.

## Remediation

Invert the Chainlink DAI/ETH price into DAI per ETH before averaging it with `DAIWethPrice`.

## Fix

**Flip the Chainlink DAI/ETH price into DAI per WETH before averaging it.** `getPriceUSD`
converts the Chainlink print, which is ETH per DAI, with `1e36 / price` and averages the result
with the pool quote, which is DAI per WETH. Only the return path changes. The storage layout and
the interface stay the same. This is the fix USSD shipped after the audit
([USSDofficial/ussd-contracts commit 58d1fe0](https://github.com/USSDofficial/ussd-contracts/commit/58d1fe09d64dffa301fe1359f9d1ea2be58dad20)).

```diff
         uint256 wethPriceUSD = ethOracle.getPriceUSD();
         (, int256 price,,,) = priceFeedDAIETH.latestRoundData();
-        // @> VULN: `price` is DAI/ETH; DAIWethPrice is DAI per WETH. Averaging them is not a DAI price.
-        return (wethPriceUSD * 1e18) / ((DAIWethPrice + uint256(price) * 1e10) / 2);
+        uint256 WETHDAIFeedPrice = 1e36 / uint256(price); // FIX: flip ETH per DAI into DAI per WETH, like the pool leg
+        return (wethPriceUSD * 1e18) / ((DAIWethPrice + WETHDAIFeedPrice) / 2);
     }
```

**Why it stops the exploit.** The harm is the collapsed divisor: 2000e18 DAI per WETH averaged
with 0.0005e18 × 1e10 = 5e24 gives a DAI price of 799680127948820, so 1 DAI mints 799 units.
With the fix the Chainlink leg is 1e36 / 0.0005e18 = 2000e18, the average is 2000e18, and
`getPriceUSD` returns 1e18. The same 1 DAI deposit would mint 1,000,000 units (1.000000 USSD).
The PoC's run requires the buggy price, so `require(price == BUGGY_PRICE)` reverts with
`inverted price`. The whole run is rolled back: the minter holds 0 DAI and no 799-unit mint exists.

**Provenance.** Sherlock's recommendation (issue 102) is to invert the Chainlink price before
averaging. USSD's commit 58d1fe0 does exactly that (`uint256 WETHDAIFeedPrice = 1e36 / uint256(price); // flip the fraction`)
and averages `(WETHDAIDexPrice + WETHDAIFeedPrice) / 2`. That also drops the `* 1e10` scale
(finding 19133). The patch takes those two lines and keeps the PoC's variable names. It leaves
out the rest of the commit: the renames, the constructor change, and the staleness check added
later.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas.sol](patch/src/test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas.sol).
[test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas_patch.sol](test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_inverted_base_mints_799_instead_of_1_ussd` (control, original code) | PASS: price 799680127948820, 1 DAI mints 799 units, minter keeps the DAI |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: price 1e18; `run()` reverts with `inverted price`; minter holds 0 DAI, no mint; the same deposit then mints 1,000,000 |
| `test_patched_priceTracksBothLegs` (functionality) | PASS: DAI priced at $1.00, $0.50 and $1.25 when both legs agree; legs of 2000 and 1600 DAI per WETH average to 1800 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed oracle. "Go to the fix" stops on the line that flips the Chainlink price.

## Sources

- [AuditVault finding 19130](https://github.com/Auditware/AuditVault/blob/main/findings/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas.md)
- [Sherlock 2023-05 USSD, issue 102](https://github.com/sherlock-audit/2023-05-USSD-judging/issues/102)
- [StableOracleDAI.sol](https://github.com/sherlock-audit/2023-05-USSD/blob/main/ussd-contracts/contracts/oracles/StableOracleDAI.sol)
- [USSD.sol calculateMint](https://github.com/sherlock-audit/2023-05-USSD/blob/main/ussd-contracts/contracts/USSD.sol)

### Taxonomy

- `vuln/oracle/wrong-feed` · `vuln/logic/price-calculation`
