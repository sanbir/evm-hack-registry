# AXION: out-of-range BOOST makes the buyback burn past the peg

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/oracle/price-manipulation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Attacker nets 472.115258506922654752 USD. Spot is pushed from 0.9 to 14.972671758443269419 |
| **Vulnerable contract** | `V3Amo.unfarmBuyBurn` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Liquidity to burn is computed from token balances on a V3 pool |

## TL;DR

`_unfarmBuyBurn` sets the burn to `totalLiquidity * (boostBalance - usdBalance) / (boostBalance + usdBalance)`, then multiplies by `LIQUIDITY_COEFF / FACTOR` (`995000 / 1_000_000`, from `V3AMO` and `MasterAMO`). On a V3 pool, single-sided BOOST increases `balanceOf` and `liquidity()` without moving the spot. The active pool is 1,000 BOOST and 900 USD, spot 0.9. Adding 1,000 BOOST out of range makes the formula burn `754.827586206896551724` instead of `52.368421052631578946`. The buyback prints a spot of `14.972671758443269419`. Selling 100 BOOST that cost 90 USD returns `562.115258506922654752` USD. Net profit is `472.115258506922654752` USD. Sizing the burn from the active reserves stops at spot `1.002220911050889085`.

## Background

Sherlock's October 2024 AXION contest, issue 114, in `V3AMO._unfarmBuyBurn`. The report says single-sided BOOST inflates the burn, the protocol buys BOOST with its own USD, and a buyer who holds BOOST can sell after the price is forced above the peg. The constants are the ones in the contest source. The pool here keeps active reserves separate from out-of-range BOOST so the spot can stay put while `balanceOf` changes, which is the V3 fact the formula ignores. The suggested fix is `quoteSwap` until the target price. The control uses the same formula on the active reserves only.

## The vulnerable code

```solidity
uint256 totalLiquidity = pool.liquidity();
uint256 boostBalance = boost.balanceOf(address(pool));
uint256 usdBalance = usd.balanceOf(address(pool));
require(boostBalance > usdBalance, "PriceNotInRange");
lastLiquidity = (totalLiquidity * (boostBalance - usdBalance)) / (boostBalance + usdBalance); // @> VULN: balances count out-of-range BOOST, so the burn is not the distance to peg
lastLiquidity = (lastLiquidity * LIQUIDITY_COEFF) / FACTOR;
```

`usdBalance` in the contest source is `toBoostAmount` of the USD balance. Both tokens here have 18 decimals, so that scale is 1.

## Root cause

V3 balances are not the spot. Out-of-range BOOST is inside `boost.balanceOf` and inside `liquidity()`, and the formula treats that as a discount to the peg. The AMO then burns its in-range position and buys BOOST until the spot is far above 1.

## Preconditions

- The active spot is below the peg: 1,000 BOOST and 900 USD.
- Anyone can add BOOST-only liquidity. That add does not move the spot.
- `unfarmBuyBurn` is public, as in the report.

## Attack walkthrough

1. The pool is seeded at spot 0.9.
2. The attacker adds 1,000 BOOST out of range. Spot is still 0.9. `boost.balanceOf` is 2,000.
3. `unfarmBuyBurn` reads those balances and schedules `754.827586206896551724` liquidity.
4. The buyback swaps the USD taken from the position back into BOOST. Spot becomes `14.972671758443269419`.
5. The attacker sells 100 BOOST, bought earlier at 0.9, for `562.115258506922654752` USD.
6. After paying the 90 USD cost, `472.115258506922654752` USD remains.
7. The control burns `52.368421052631578946` and stops at spot `1.002220911050889085`.

## Diagrams

```mermaid
flowchart TD
    A["Active spot is 0.9 on 1000 BOOST and 900 USD"] --> B["Add 1000 BOOST out of range"]
    B --> C["Spot stays 0.9 and boost balance is 2000"]
    C --> D["VULN burn is 754.827586206896551724"]
    D --> E["Buyback prints spot 14.972671758443269419"]
    E --> F["100 BOOST sells for 562.115258506922654752 USD"]
    F --> G["Net profit is 472.115258506922654752 USD"]
    C --> H["Control uses active reserves only"]
    H --> I["Control spot stops at 1.002220911050889085"]
```

## Impact

The AMO spends its USD to push BOOST from 0.9 through the peg to about 14.97. The attacker, who bought 100 BOOST at 0.9, receives `562.115258506922654752` USD and keeps `472.115258506922654752` after the 90 USD cost. That USD came out of the pool the AMO had just filled. The control does not pay that profit.

## Remediation

Size the burn with `quoteSwap` against the pool's spot, as issue 114 recommends. Do not derive it from `balanceOf` on a concentrated-liquidity pool.

## Fix

**Quote the buyback burn from the spot's distance to peg.** `unfarmBuyBurn` reads `pool.spotPrice()` and `pool.activeLiquidity()`, then sets the remaining fraction to `sqrt(spot)`. With spot 0.9 that burns `51.316701949486201000` of the 1000 active liquidity and `burnAndBuy` lands at spot `1.000000000000000001`. Storage layout and the external interface stay the same. `V3AmoFixed` is unchanged. This is the quote-to-target idea AXION wrote for issue 114 ([PR 7](https://github.com/AXION-MONEY/liquidity-amo/pull/7)): quote the swap to the peg, convert that amount to position liquidity, and ignore pool token balances.

```diff
     function unfarmBuyBurn() external returns (uint256 liquidity, uint256 newBoostPrice) {
-        uint256 totalLiquidity = pool.liquidity();
-        uint256 boostBalance = boost.balanceOf(address(pool));
-        uint256 usdBalance = usd.balanceOf(address(pool));
-        require(boostBalance > usdBalance, "PriceNotInRange");
-        lastLiquidity = (totalLiquidity * (boostBalance - usdBalance)) / (boostBalance + usdBalance); // @> VULN: balances count out-of-range BOOST, so the burn is not the distance to peg
-        lastLiquidity = (lastLiquidity * LIQUIDITY_COEFF) / FACTOR;
-        liquidity = lastLiquidity;
+        uint256 spot = pool.spotPrice();
+        require(spot < 1e18, "PriceNotInRange");
+        uint256 positionLiquidity = pool.activeLiquidity();
+        // Quote the burn from the spot's distance to peg, not from token balances.
+        // After burnAndBuy, price = spot / (1 - f)^2, so remaining fraction sqrt(spot)
+        // lands the buyback on the 1.0 peg. Out-of-range BOOST does not enter this.
+        uint256 remaining = _sqrt(spot * 1e18);
+        liquidity = positionLiquidity - (positionLiquidity * remaining) / 1e18; // FIX: quote to peg
+        if (liquidity > positionLiquidity) liquidity = positionLiquidity;
+        lastLiquidity = liquidity;
         usd.approve(address(pool), type(uint256).max);
         newBoostPrice = pool.burnAndBuy(liquidity);
         lastPrice = newBoostPrice;
         uint256 got = boost.balanceOf(address(this));
         if (got != 0) boost.transfer(address(0x000000000000000000000000000000000000dEaD), got);
     }
+
+    function _sqrt(uint256 x) internal pure returns (uint256 z) {
+        if (x == 0) return 0;
+        z = x;
+        uint256 y = (x + 1) / 2;
+        while (y < z) {
+            z = y;
+            y = (x / y + y) / 2;
+        }
+    }
```

**Why it stops the exploit.** The run still seeds 1000 BOOST / 900 USD and adds 1000 BOOST out of range, so `balanceOf` is 2000 and spot is still 0.9. The patched quote ignores those balances and burns `51.316701949486201000`. Spot after the buyback is `1.000000000000000001`, not `14.972671758443269419`. `run()` then hits `require(burned == 754827586206896551724, "overburn")` and reverts, so the 100 BOOST sale never pays `562.115258506922654752` USD. Replaying the same seed, side add, buyback and sale against the patched AMO, the sale returns `90.000000000000000103` USD and the leftover after the 90 USD cost is 103 wei.

**Provenance.** Issue 114's mitigation is to use `quoteSwap` until the target price. AXION's [PR 7](https://github.com/AXION-MONEY/liquidity-amo/pull/7) (commit `5393926`, later merged into `release/resolved_issues` as `f69cbc31`) replaced the balance formula with a `quoteSwap` of the USD needed to reach `targetSqrtPriceX96`, then `_getLiquidityForUsdAmount`. The later `develop` branch still quotes the swap to the target and caps at position liquidity. This PoC's pool has no `quoteSwap`; the patch applies that quote to the model's `burnAndBuy`, where remaining liquidity `sqrt(spot)` is the constant-product amount that lands on the 1.0 peg. The PoC control that reuses the old formula on active reserves is a different check and is left as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo.sol](patch/src/test/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo.sol); [test/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo_patch.sol](test/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_side_boost_pushes_the_buyback_through_the_peg` (control, original code) | PASS: burn `754827586206896551724`, spot `14972671758443269419`, sale `562115258506922654752`, profit `472115258506922654752` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `overburn`; replayed burn `51316701949486201000`, spot `1000000000000000001`, sale `90000000000000000103`, leftover `103` |
| `test_patched_buybackStillReachesPeg` (honest buyback) | PASS: no side BOOST, burn `51316701949486201000`, spot `1000000000000000001`, 100 BOOST still sells for `90000000000000000103` USD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed AMO. "Go to the fix" stops on the `sqrt(spot)` quote that sizes the burn.

## How to reproduce

```bash
cd 43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo_exp
forge test -vv
```

`test_exploit_side_boost_pushes_the_buyback_through_the_peg` asserts the burn, the spot, the sale, and the net profit. `test_control_active_reserves_stop_at_the_peg` asserts a burn of `52368421052631578946` and a spot of `1002220911050889085`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo.md
- Sherlock issue 114: https://github.com/sherlock-audit/2024-10-axion-judging/issues/114
- Formula: https://github.com/sherlock-audit/2024-10-axion/blob/main/liquidity-amo/contracts/V3AMO.sol
- `LIQUIDITY_COEFF = 995000`, `FACTOR = 10 ** 6` in `V3AMO` and `MasterAMO`
