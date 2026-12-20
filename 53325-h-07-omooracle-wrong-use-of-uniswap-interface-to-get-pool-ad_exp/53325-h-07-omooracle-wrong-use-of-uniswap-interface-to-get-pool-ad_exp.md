# Omo — the oracle reads the factory and lends 100 USD against a 1 USD pool

> **Vulnerability classes:** vuln/oracle/wrong-feed · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Omo |
| **Finding** | Pashov Audit Group H-07, AuditVault 53325 |
| **Vulnerable code** | `OmoOracle.getLiquidityAmounts` |
| **Harm** | Price 100e18 and a 100e18 borrow; the position's pool is priced at 1e18 |
| **Chain** | local synthetic |

## TL;DR

`getLiquidityAmounts` needs the Uniswap V3 pool for the NFT position so it can read `slot0`. It casts `nftManager.factory()` to `IUniswapV3Pool` and calls `slot0` on that address. The factory is not the pool. In this reduction the factory's `slot0` is `10 << 96`, a price of 100e18. The pool returned by `getPool(token0, token1, fee)` is `1 << 96`, a price of 1e18. Both tokens use 18 decimals. The lender then pays `amount1`, so the borrower receives 100e18 USD for 1e18 of liquidity. The corrected call lends 1e18.

## The vulnerable code

```solidity
function getLiquidityAmounts(
    address _positionManager,
    uint256 tokenId,
    uint128 liquidity
) public view returns (uint256 amount0, uint256 amount1) {
    if (liquidity == 0) return (0, 0); // Handle zero liquidity case
    INonfungiblePositionManager nftManager = INonfungiblePositionManager(_positionManager);
    // positions() supplies token0, token1, fee, tickLower, tickUpper
    // @> VULN: factory() is the factory, not the position's pool, so slot0 is the wrong price.
    IUniswapV3Pool pool = IUniswapV3Pool(nftManager.factory()); //Wrong pool address
    (uint160 sqrtPriceX96,,,,,,) = pool.slot0();
    (amount0, amount1) = LiquidityAmounts.getAmountsForLiquidity(
        sqrtPriceX96,
        TickMath.getSqrtRatioAtTick(tickLower),
        TickMath.getSqrtRatioAtTick(tickUpper),
        liquidity
    );
}
```

`borrow` sets the debt to `amount1`. With `liquidity = 1e18`, `amount1` equals the price. The factory price is 100e18, so the transfer is 100e18 USD.

```diff
- IUniswapV3Pool pool = IUniswapV3Pool(nftManager.factory());
+ address poolAddress = IUniswapV3Factory(nftManager.factory()).getPool(token0, token1, fee);
+ IUniswapV3Pool pool = IUniswapV3Pool(poolAddress);
  (uint160 sqrtPriceX96,,,,,,) = pool.slot0();
```

## Root cause

`INonfungiblePositionManager.factory()` returns the factory, which is how you *find* a pool. It is not a pool. `slot0` on that address is some other contract's storage. The position already exposes `token0`, `token1`, and `fee` from `positions(tokenId)`. Those three arguments are what `IUniswapV3Factory.getPool` needs.

## Preconditions

The position manager's factory is a contract whose `slot0` does not match the pool for the position. Here the factory reports price 100e18 and `getPool` returns a pool at price 1e18. The lender holds 100e18 USD. No special role is required to call `borrow`.

## Attack walkthrough

1. The lender is minted 100 USD.
2. The caller borrows against 1e18 of liquidity.
3. `getLiquidityAmounts` casts `factory()` to `IUniswapV3Pool` and reads `slot0`.
4. That sqrt price is `10 << 96`. The price is `100 * 1e18`.
5. `amount1` is `100e18`. `borrow` transfers 100e18 USD to the caller.
6. `fairPrice` calls `getPool(token0, token1, 3000)` and reads the real pool: price `1e18`.

The control uses the diff above on the same factory and the same pool. The quote is 1e18 and the transfer is 1e18. 99e18 stays in the lender.

## Diagrams

```mermaid
flowchart TD
    A["Factory slot0 price is 100e18"] --> B["Real pool price is 1e18"]
    B --> C["VULN: oracle casts factory to the pool"]
    C --> D["amount1 and the borrow are 100e18 USD"]
    D --> E["Fixed getPool reads price 1e18 and lends 1e18"]
```

## Impact

The borrower is paid 100e18 USD for a position the real pool prices at 1e18. The lender is short 99e18 on this call. Any mint or borrow sized off `getLiquidityAmounts` inherits the same price.

## Remediation

Read `token0`, `token1`, and `fee` from `positions(tokenId)`, call `IUniswapV3Factory(nftManager.factory()).getPool(token0, token1, fee)`, and read `slot0` on that address.

## Fix

**Resolve the position pool with `factory.getPool` before reading `slot0`.** `getLiquidityAmounts` still unpacks `token0`, `token1`, `fee`, `tickLower` and `tickUpper` from `positions(tokenId)`. It now calls `IUniswapV3Factory(nftManager.factory()).getPool(token0, token1, fee)` and reads `slot0` on that pool. Storage layout and the `getLiquidityAmounts` / `borrow` interfaces are unchanged.

```diff
         if (token0 == token1 && fee == 0) return (0, 0);
-        // @> VULN: factory() is the factory, not the position's pool, so slot0 is the wrong price.
-        IUniswapV3Pool pool = IUniswapV3Pool(nftManager.factory()); //Wrong pool address
+        // FIX: resolve the position's pool from token0, token1 and fee
+        address poolAddress = IUniswapV3Factory(nftManager.factory()).getPool(token0, token1, fee);
+        IUniswapV3Pool pool = IUniswapV3Pool(poolAddress);
         (uint160 sqrtPriceX96,,,,,,) = pool.slot0();
```

**Why it stops the exploit.** The same `run()` still mints 100 USD to the oracle and borrows against 1e18 of liquidity. The patched oracle prices that liquidity from the real pool, whose sqrt price is `1 << 96`, so `amount1` and the quote are 1e18. `borrow` pays 1 USD. `require(quoted == 100 ether, "price is not the factory's 100")` then reverts, the run rolls back, and the attacker receives 0 USD. An honest borrow against the same 1e18 of liquidity still quotes 1e18, pays 1 USD, and leaves 99 USD in the oracle.

**Provenance.** Pashov H-07 recommends catching `token0`, `token1` and `fee` from `nftManager.positions(tokenId)` and calling `IUniswapV3Factory(nftManager.factory()).getPool(token0, token1, fee)` before `slot0` ([Omo security review](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md)). The [PDF](https://github.com/pashov/audits/blob/master/team/pdf/Omo-security-review_2025-01-25.pdf) marks H-07 Resolved against fixes commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef` of `omo-protocol/omo-mvp`. That repository returns 404, so the shipped source could not be inspected. This PoC already unpacks `token0`, `token1` and `fee`; the patch applies the recommended `getPool` lookup. `OracleFixed` in the original test file is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad.sol](patch/src/test/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad.sol); [test/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad_patch.sol](test/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_borrows_off_the_factory_price` (control, original code) | PASS: quoted 100e18, borrowed 100e18, fair pool price 1e18, attacker received 100 USD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `price is not the factory's 100`; attacker USD 0 |
| `test_patched_honestBorrowPaysThePoolPrice` (functionality) | PASS: `amount1` 1e18, quoted 1e18, borrow pays 1 USD, oracle keeps 99 USD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed oracle. "Go to the fix" stops on the `getPool` call that now supplies the position's pool.

## How to reproduce

```bash
cd 53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md
- Reviewed tree: https://github.com/omo-protocol/omo-mvp/tree/c52b6d39ec34f640533c4fd30310e1fba31f5f39
