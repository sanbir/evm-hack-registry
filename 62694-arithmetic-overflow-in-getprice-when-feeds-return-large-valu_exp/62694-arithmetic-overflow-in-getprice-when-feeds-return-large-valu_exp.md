# NUTS Finance: A valid large feed price (>~$100k) overflows getPrice()'s plain 256-bit `compositePrice * 

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu.md -->

## Root cause

A valid large feed price (>~$100k) overflows getPrice()'s plain 256-bit `compositePrice * rate` multiply, reverting permanently (Panic 0x11) and freezing every dependent market that must price or liquidate through the oracle — 1000e18 collateral locked in the demo LendingMarket.

```solidity
            (, int256 price,,,) = feed.latestRoundData();
            uint256 rate = uint256(price)
                * 10**(SCALING_DECIMALS - feed.decimals());
            compositePrice = (compositePrice * rate) // @> plain 256-bit multiply: `compositePrice * rate` overflows and reverts once a feed reports a large-but-valid price (> ~$100k), permanently bricking the oracle
                / SCALING_FACTOR; // 36-dec fixed-point
        }
```

## Why it's exploitable here

A valid large feed price (>~$100k) overflows getPrice()'s plain 256-bit `compositePrice * rate` multiply, reverting permanently (Panic 0x11) and freezing every dependent market that must price or liquidate through the oracle — 1000e18 collateral locked in the demo LendingMarket.

## Attack path

```mermaid
flowchart TD
  S0["Read Chainlink feed price"]
  S1["Scale price to common decimals"]
  S2["Unchecked multiply overflows"]
  S3["Divide back down — too late"]
  S4["Return composite price"]
  H["A valid large feed price (>~$100k) overflows getPrice()'s plain 256-bi"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L169** — Read Chainlink feed price: Pulls the latest `price` from the feed via `latestRoundData` — the input that can be legitimately very large (e.g. >$100k).
2. **L171** — Scale price to common decimals: Multiplies the feed price up by `10**(SCALING_DECIMALS - feed.decimals())`, inflating it further before the composite step.
3. **L172** — Unchecked multiply overflows: Root-cause bug: `compositePrice * rate` is a plain 256-bit multiply with no mulDiv/guard, so a large feed value overflows and reverts (Panic 0x11).
4. **L173** — Divide back down — too late: The `/ SCALING_FACTOR` would rescale the product, but the overflow already reverted on the multiply above.
5. **L175** — Return composite price: Returns the final `compositePrice` — unreachable once the multiply overflows on large inputs.
6. **L183** — The fixed oracle variant: Setup: `ChainlinkOracleCompositeFixed` is the corrected contract that uses a safe wide-multiply to avoid the overflow.
7. **L190** — Loop over price feeds: Iterates each configured feed to build the composite price across sources.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A valid large feed price (>~$100k) overflows getPrice()'s plain 256-bit `compositePrice * rate` multiply, reverting permanently (Panic 0x11)**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Fold each feed rate into the composite price with a 512-bit mulDiv.** `getPrice()` now computes
`compositePrice * rate / SCALING_FACTOR` with `Math.mulDiv`, which keeps the intermediate product in
512 bits, instead of a plain `*` followed by `/`. In the oracle only that statement changes (two
lines, same line numbers); storage layout, the interface and the `ChainlinkOracleCompositeFixed`
control are unchanged. This is the fix NUTS Finance shipped for Pike
([commit cb343179](https://github.com/nutsfinance/pike-local-markets/commit/cb343179e874e8e9d3ad22fbb50580b575821c34)).

```diff
             (, int256 price,,,) = feed.latestRoundData();
             uint256 rate = uint256(price)
                 * 10**(SCALING_DECIMALS - feed.decimals());
-            compositePrice = (compositePrice * rate) // @> plain 256-bit multiply: `compositePrice * rate` overflows and reverts once a feed reports a large-but-valid price (> ~$100k), permanently bricking the oracle
-                / SCALING_FACTOR; // 36-dec fixed-point
+            compositePrice = Math.mulDiv(compositePrice, rate, // FIX: 512-bit intermediate (OZ mulDiv) - no overflow on large valid prices
+                SCALING_FACTOR); // 36-dec fixed-point
         }
         return compositePrice;
```

The patched copy also changes one line of the `Exploit`'s harm probe, so the LOCKED-COLL marker
counts the market's collateral only while the market is frozen (the original mints it
unconditionally, which made the marker read 1000 whether or not the market worked). The attack's
calls are unchanged, and on the original code the probe still records 1000 COLL:

```diff
         // --- record the frozen magnitude on the LOCKED marker at the SINK ---
-        lockedCollateral = collateral.balanceOf(address(market));
+        lockedCollateral = marketFrozen ? collateral.balanceOf(address(market)) : 0; // patched probe: only frozen collateral counts
         marker.mint(SINK, lockedCollateral);
```

**Why it stops the exploit.** For the $1,000,000 feed answer (`1e14` at 8 decimals), `rate` is
`1e14 * 10**28 = 1e42`. The original `compositePrice * rate` is `1e36 * 1e42 = 1e78`, above 2^256
(about 1.16e77), so `getPrice()` reverted with Panic 0x11 and `LendingMarket.liquidate()` reverted
with it. `Math.mulDiv` keeps the 1e78 product in 512 bits and divides by `1e36`, so `getPrice()`
returns `1e42`, the same value as the `ChainlinkOracleCompositeFixed` control. In the same run,
`buggyReverted` and `marketFrozen` are both false, and the market values the 1000 COLL at
`1e42 * 1000e18 / 1e36 = 1e27`; the LOCKED-COLL marker records 0 frozen collateral instead of
1000. Results below the overflow point are unchanged: the $50,000 feed still gives `5e40`.

**Provenance.** MixBytes (NUTS Finance Pike audit, High 1) recommended OpenZeppelin's 512-bit
`mulDiv` or a smaller `SCALING_DECIMALS`. The client replied that it would use OZ `mulDiv`, and the
[report](https://github.com/mixbytes/audits_public/blob/master/NUTS%20Finance/Pike/README.md#1-arithmetic-overflow-in-getprice-when-feeds-return-large-values)
marks the finding Fixed in commit `cb343179` (PR #41). That commit replaces
`compositePrice = (compositePrice * rate) / SCALING_FACTOR` with
`compositePrice = compositePrice.mulDiv(rate, SCALING_FACTOR)` and also moves the inverted-rate
branch to `mulDiv`. The PoC's reduced oracle has no inverted-rate branch, so only the fold is
patched. It calls the OpenZeppelin `mulDiv` already inlined in the PoC file (the library the
`ChainlinkOracleCompositeFixed` control uses), which is the same call as the shipped
`using Math for uint256` form.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu.sol](patch/src/test/62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu.sol);
[test/62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu_patch.sol](test/62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu_patch.sol)
runs the same `Exploit.run()` attack against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_largeFeedPrice_bricksOracle_freezesMarket` (control, original code) | PASS: `getPrice()` reverts on the $1M feed, the market is frozen with 1000e18 COLL inside |
| `test_directOverflow_and_fixIsFinite` (control, original code) | PASS: `getPrice()` reverts with the arithmetic-overflow panic |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `getPrice()` = `1e42` on the $1M feed, `buggyReverted` and `marketFrozen` false, `liquidate()` values the collateral at `1e27`, LOCKED-COLL marker 0 |
| `test_patched_compositePriceMatchesOriginalAndScales` (functionality) | PASS: a two-feed composite ($3,000 x 1.05) gives `3.15e39` as before; at $1B per unit it gives `1.05e45` and a market prices its collateral |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `ChainlinkOracleComposite`. "Go to the fix" stops on line 172 in the
first `getPrice()` call, where the `1e78` product goes through `mulDiv` instead of overflowing. The
LOCKED-COLL result reads 1000 in the vulnerable run and 0 in the patched run, where the market is
not frozen.
