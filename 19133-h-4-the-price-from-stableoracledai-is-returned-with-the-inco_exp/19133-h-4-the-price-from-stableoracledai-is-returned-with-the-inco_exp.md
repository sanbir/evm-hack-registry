# USSD StableOracleDAI — an extra 1e10 on an 18-decimal DAI/ETH feed

> **Vulnerability classes:** vuln/oracle/wrong-feed · vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco.md -->
<!-- date: 2023-05 -->

## Key info

| | |
|---|---|
| **Protocol** | USSD (Autonomous Secure Dollar) |
| **Finding** | Sherlock 2023-05 H-4, AuditVault 19133 |
| **Vulnerable code** | `StableOracleDAI.getPriceUSD` |
| **Harm** | 1 DAI mints `5000000025000000125000000625` USSD instead of 1 USSD |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`StableOracleDAI.getPriceUSD` assumes the Chainlink DAI/ETH answer is 8 decimals and multiplies it by `1e10`. The feed is already 18 decimals. With both legs at `2e18`, the returned DAI/USD price is `199999999` instead of `1e18`. `mintForToken` then mints about 5.000000024e9 times too much USSD for a 1 DAI deposit.

## The vulnerable code

The return expression is the audited line. The Uniswap quote and the Chainlink answer are both 18-decimal `2e18` in this reduction, which is the shape the report describes (the other protocol feeds are 8 decimals; DAI/ETH is not).

```solidity
(, int256 price,,,) = priceFeedDAIETH.latestRoundData();
// @> VULN: `price` is 18 decimals; `* 1e10` treats it as 8 and collapses DAI/USD.
return (wethPriceUSD * 1e18) / ((DAIWethPrice + uint256(price) * 1e10) / 2);
```

Fair form, which the control uses:

```solidity
return (wethPriceUSD * 1e18) / ((DAIWethPrice + uint256(price)) / 2);
```

## Root cause

The average in the denominator mixes a 18-decimal Uniswap DAI-per-ETH quote with a Chainlink DAI/ETH answer that the author scaled as if it were 8 decimals. `uint256(price) * 1e10` dominates the sum. Integer division then yields `199999999` rather than `1e18`.

`mintForToken` does `ussdOut = daiAmount * 1e18 / price`. For `daiAmount = 1e18`:

- fair price `1e18` mints `1e18` USSD
- buggy price `199999999` mints `5000000025000000125000000625` USSD

## Preconditions

The oracle is wired to a DAI/ETH source that already returns 18 decimals, which is what Chainlink publishes for that pair. No special caller privilege is required. One DAI and an approval of the minter are enough.

## Attack walkthrough

1. The attacker deposits 1 DAI through `mintForToken`.
2. The minter calls `StableOracleDAI.getPriceUSD`.
3. The return statement multiplies the 18-decimal Chainlink answer by `1e10`.
4. The minter mints `5000000025000000125000000625` USSD to the attacker. A fair oracle would have minted `1e18`.

The fixed oracle, given the same feeds, returns exactly `1e18`.

## Diagrams

```mermaid
flowchart TD
    A["Attacker deposits 1 DAI"] --> B["mintForToken calls getPriceUSD"]
    B --> C["Uniswap quote and Chainlink DAI/ETH are both 2e18"]
    C --> D["VULN: price is multiplied by 1e10"]
    D --> E["Returned DAI/USD price is 199999999 instead of 1e18"]
    E --> F["Minter issues about 5e27 USSD"]
```

## Impact

One unit of DAI buys about five billion times the USSD the peg promises. That is unbacked issuance against the collateral the oracle is supposed to price at one dollar.

## Remediation

Drop the `* 1e10` on the DAI/ETH leg, or scale each feed by its own `decimals()` instead of a hardcoded 8-decimal assumption.

## Fix

**Average the 18-decimal DAI/ETH answer without the extra 1e10.** The return expression of
`getPriceUSD` adds `uint256(price)` to the DEX quote as is. That is the only change: the
storage layout, the interface, the feeds and the `(a + b) / 2` average are as before. This is
the decimal part of the fix USSD shipped in
[commit 58d1fe0](https://github.com/USSDofficial/ussd-contracts/commit/58d1fe09d64dffa301fe1359f9d1ea2be58dad20).

```diff
         (, int256 price,,,) = priceFeedDAIETH.latestRoundData();
-        // @> VULN: `price` is 18 decimals; `* 1e10` treats it as 8 and collapses DAI/USD.
-        return (wethPriceUSD * 1e18) / ((DAIWethPrice + uint256(price) * 1e10) / 2);
+        // FIX: Chainlink DAI/ETH is already 18 decimals, so `price` is averaged as is (no `* 1e10`).
+        return (wethPriceUSD * 1e18) / ((DAIWethPrice + uint256(price)) / 2);
     }
```

**Why it stops the exploit.** The harm is the collapsed price: the Chainlink leg was counted as
`2e28` instead of `2e18`, so `getPriceUSD` returned `199999999` and 1 DAI minted
`5000000025000000125000000625` USSD. With the fix both legs are `2e18`, the oracle returns `1e18`,
and the same 1 DAI deposit mints exactly `1e18` USSD. The run's check that it received the buggy
amount (`require(... == BUGGY_MINT, "overmint")`) reverts with `overmint`, the whole run is rolled
back: no USSD is minted and the attacker keeps its 1 DAI.

**Provenance.** USSD removed the `* 1e10` from `StableOracleDAI.getPriceUSD` in commit
[58d1fe0](https://github.com/USSDofficial/ussd-contracts/commit/58d1fe09d64dffa301fe1359f9d1ea2be58dad20)
of USSDofficial/ussd-contracts (June 2023, after the Sherlock contest). The same commit also
inverts the Chainlink answer (`1e36 / uint256(price)`) to fix a separate finding (H-1, the
inverted DAI/ETH base rate) and renames the variables; the patch adopts only the decimal part,
which is what this finding is about (in this reduction both legs are already the same
quantity, so the inversion does not apply). The Sherlock recommendation's diff,
`(DAIWethPrice + uint256(price) / 2)`, puts the parentheses in the wrong place and would halve only
the Chainlink leg; the patch keeps the original average.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco.sol](patch/src/test/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco.sol);
[test/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco_patch.sol](test/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_overmints_ussd` (control, original code) | PASS: 1 DAI mints 5000000025000000125000000625 USSD |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `overmint`; 0 USSD minted, attacker keeps 1 DAI; DAI/USD is `1e18`, 1 DAI would mint `1e18` USSD |
| `test_patched_honestMintAndPriceTracksFeeds` (functionality) | PASS: 250 DAI mints 250 USSD; price `1e18` with legs at 2000/2000 and 1990/2010, `0.8e18` with DAI at 2500 per ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed oracle. "Go to the fix" stops on the last instruction of the price
computation; via-IR attributes the fixed return's arithmetic to the `latestRoundData()` line just
above it.

## How to reproduce

```bash
cd 19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco.md
- Sherlock contest: https://github.com/sherlock-audit/2023-05-USSD-judging/issues/236
- Audited oracle: https://github.com/sherlock-audit/2023-05-USSD/blob/main/ussd-contracts/contracts/oracles/StableOracleDAI.sol
