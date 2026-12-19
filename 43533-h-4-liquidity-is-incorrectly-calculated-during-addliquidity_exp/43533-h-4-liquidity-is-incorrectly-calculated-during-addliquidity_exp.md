# An unbalanced LP position makes the AMO quote 4,000 liquidity for 1,000 USD, and the USD stays put

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 USD remains in the AMO. The mint reverts because the quote is 4,000 liquidity |
| **Vulnerable contract** | `SolidlyV3AMO._addLiquidity` |
| **Attacker EOA** | `0x423368f94e1bf9c72919ca9777b548aaf6352d26` (any LP) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Liquidity is scaled by in-range liquidity over the USD balance, which a one-sided position can inflate |

## TL;DR

`_addLiquidity` sets `liquidity = usdAmount * pool.liquidity() / usd.balanceOf(pool)`. The pool starts at 1,000 liquidity and 1,000 USD. A one-sided BOOST position adds 3,000 liquidity and no USD. The quote for a 1,000 USD add becomes 4,000. The mint charges 1 USD per liquidity, asks for 4,000 USD, and reverts. The 1,000 USD is still in the AMO. `getLiquidityForAmount1` quotes 1,000, the mint succeeds, and the pool's USD balance rises from 1,000 to 2,000.

## Background

Sherlock's October 2024 Axion contest, issue 280 (H-4), reported by pkqs90 and others. Solidly V3 uses the Uniswap V3 liquidity definition. `pool.liquidity()` is the in-range liquidity, not the USD inventory. Anyone can mint a position. The report's mitigation is Uniswap's `LiquidityAmounts.getLiquidityForAmounts`.

## The vulnerable code

```solidity
uint128 currentLiquidity = pool.liquidity();
// @> VULN: liquidity is scaled by in-range liquidity over the USD balance, so a one-sided position inflates the quote
liquidity = (usdAmount * currentLiquidity) / usd.balanceOf(address(pool));
quotedLiquidity = liquidity;
try pool.mint(address(this), -100, 100, uint128(liquidity), 0, 0, deadline) returns (uint256 amount0, uint256 amount1) {
```

The catch sets `mintReverted`. Nothing in this contract moves the USD out by any other path.

## Root cause

Dividing by the USD balance treats that balance as if it backed all in-range liquidity. A position near the USD edge adds liquidity for BOOST and almost no USD, so the ratio `liquidity / usdBalance` jumps. The quote then asks for more liquidity than `usdAmount` can pay at the pool's price.

## Preconditions

- The pool has 1,000 in-range liquidity and 1,000 USD. One unit of liquidity costs 1 USD.
- An LP adds 3,000 liquidity with BOOST only. Liquidity is 4,000. USD in the pool is still 1,000.
- The AMO is given 1,000 USD and calls `addLiquidity`.

## Attack walkthrough

1. Mint 3,000 BOOST and call `mintUnbalanced`. Pool liquidity is 4,000. Pool USD is 1,000.
2. Mint 1,000 USD to the AMO and call `addLiquidity`.
3. The quote is `1000 * 4000 / 1000 = 4000`.
4. The mint tries to pull 4,000 USD. The AMO approved 1,000. The pull reverts and the catch records it.
5. The AMO still holds 1,000 USD. The pool still holds 1,000 USD.
6. The control quotes 1,000 liquidity. The mint spends the 1,000 USD and the pool holds 2,000.

## Diagrams

```mermaid
flowchart TD
    A["Pool has 1,000 liquidity and 1,000 USD"] --> B["Attacker adds 3,000 liquidity in BOOST only"]
    B --> C["Liquidity is 4,000 and USD in the pool is still 1,000"]
    C --> D["VULN quotes 1,000 times 4,000 over 1,000"]
    D --> E["Mint wants 4,000 USD and reverts"]
    E --> F["1,000 USD stays in the AMO"]
    C --> G["Control quotes liquidity from the USD amount"]
    G --> H["Control spends the 1,000 USD into the pool"]
```

## Impact

The 1,000 USD that was funded for the peg add cannot enter the pool. `addLiquidity` is the AMO's spend path, and the same one-sided liquidity makes every later quote too large. The peg inventory sits in the AMO until the quote is fixed or the extra liquidity is removed.

## Remediation

Quote liquidity with the Uniswap V3 amount formula from the current sqrt price and the position's tick range, and take the minimum of the token0 and token1 results. Do not scale by `pool.liquidity() / usd.balanceOf(pool)`.

## Fix

**Quote addLiquidity from the USD amount, not pool liquidity over the USD balance.** `_addLiquidity` now sets `liquidity = usdAmount * 1e18 / pool.USD_PER_LIQ()`. Storage layout and the external interface are unchanged. This is the reduced-model form of the quote Axion shipped ([commit 324310c](https://github.com/AXION-MONEY/liquidity-amo/commit/324310cbd1dac8471203df632a74920c30e632a9)): `_getLiquidityForUsdAmount` calling `LiquidityAmounts.getLiquidityForAmounts`.

```diff
         usd.approve(address(pool), usdAmount);
-        uint128 currentLiquidity = pool.liquidity();
-        // @> VULN: liquidity is scaled by in-range liquidity over the USD balance, so a one-sided position inflates the quote
-        liquidity = (usdAmount * currentLiquidity) / usd.balanceOf(address(pool));
+        // FIX: quote liquidity from the USD amount at this pool's price (1 USD per liquidity),
+        // the reduced-model form of LiquidityAmounts.getLiquidityForAmounts.
+        liquidity = (usdAmount * 1 ether) / pool.USD_PER_LIQ();
         quotedLiquidity = liquidity;
```

**Why it stops the exploit.** After the one-sided mint, in-range liquidity is 4,000 and the pool still holds 1,000 USD. The old quote `1000 * 4000 / 1000` asked for 4,000 liquidity, the mint wanted 4,000 USD, and 1,000 USD stayed in the AMO. The new quote is 1,000. The mint spends that 1,000 USD and pool liquidity becomes 5,000. `run()` then hits `require(pool.liquidity() == 4000 ether, "liq")` and reverts, so the whole run rolls back: the AMO holds 0 USD and the pool is back at 1,000 USD. Replaying the same unbalanced mint and `addLiquidity(1000 ether)` against the patched AMO quotes 1,000, spends the 1,000 USD, and leaves the pool with 2,000 USD.

**Provenance.** Sherlock issue 280 recommended Uniswap V3 `LiquidityAmounts`. Axion's commit 324310c ("resolve issue 280") replaced the `pool.liquidity() / usd.balanceOf(pool)` quote with `_getLiquidityForUsdAmount`. [PR #12](https://github.com/AXION-MONEY/liquidity-amo/pull/12) was closed on GitHub without a merge click; the same commit was merged into `release/resolved_issues` (`6fcffd3`), and current `main` `V3AMO` still quotes with `LiquidityAmounts`. This reduction has no ticks or `slot0`, and the pool charges 1 USD per liquidity, so the patch uses that price. The commit's mint-callback rewrite, deadline removal, and `InsufficientTokenSpent` check are left out: this pool still pulls via `transferFrom`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity.sol](patch/src/test/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity.sol); [test/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity_patch.sol](test/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflated_quote_locks_1000_usd` (control, original code) | PASS: quote 4,000, 1,000 USD left in the AMO, pool USD still 1,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `liq`; after rollback the AMO holds 0 USD; replay quotes 1,000 and the pool holds 2,000 USD |
| `test_patched_addLiquiditySpendsTheUsd` (functionality) | PASS: balanced add quotes 1,000 and spends 1,000 USD; a later add after a one-sided mint still quotes 1,000 and spends another 1,000 USD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed AMO. "Go to the fix" stops on the quote that now returns 1,000.

## How to reproduce

```bash
cd 43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity_exp
forge test -vv
```

`test_exploit_inflated_quote_locks_1000_usd` asserts a quote of 4,000 and 1,000 USD left in the AMO. `test_control_amount1_quote_deploys_the_1000_usd` asserts the fair mint moves that 1,000 into the pool. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity.md
- Sherlock issue 280: https://github.com/sherlock-audit/2024-10-axion-judging/issues/280
