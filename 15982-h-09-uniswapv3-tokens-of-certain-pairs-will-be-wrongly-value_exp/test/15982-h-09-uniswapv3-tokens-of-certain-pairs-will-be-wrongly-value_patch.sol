// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the same-decimal branch of
// UniswapV3OracleWrapper.getTokenPrice scales token0Price by 1e36 (not 1e18) before
// dividing by token1Price, and divides by 1e18 (not 1e9) after the 2**96 shift, the
// fix ParaSpace shipped in paraspace-core commit 1a2d7d1. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value.sol";

// Patch verification for finding 15982 (ParaSpace H-09, sqrtPriceX96 truncates to 0).
// The control (the healthy position is liquidated on the original code) is the PoC's
// own test, test/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding15982PatchTest is Test {
    uint128 internal constant LIQUIDITY = 1_000_000 ether;

    function _pair(uint256 p0, uint256 p1) internal pure returns (UniswapV3OracleWrapper.PairOracleData memory) {
        return UniswapV3OracleWrapper.PairOracleData({
            token0Price: p0, token1Price: p1, token0Decimal: 18, token1Decimal: 18, sqrtPriceX96: 0
        });
    }

    function _position() internal pure returns (UniswapV3OracleWrapper.PositionData memory) {
        return UniswapV3OracleWrapper.PositionData({tickLower: -1000, tickUpper: 1000, liquidity: LIQUIDITY});
    }

    /// Same run, patched wrapper: sqrtPriceX96 is no longer 0 for the extreme pair, the
    /// position is not valued as token0-only, so the exploit's "should undervalue" check
    /// fails and the healthy position is never liquidated.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UniswapV3OracleWrapper wrapper = e.wrapper();
        HealthCheck health = e.health();

        vm.expectRevert(bytes("should undervalue"));
        e.run();

        // The run was rolled back: no debt set, nothing liquidated.
        assertFalse(health.liquidated(), "healthy position not liquidated");
        assertFalse(e.wronglyLiquidated(), "no wrong liquidation recorded");
        assertEq(health.debt(), 0, "no debt set");

        // The same extreme pair ($1 token0, token1 priced at 1e36+1) is no longer valued at
        // the liquidity amount in token0 (1e24, the vulnerable value).
        UniswapV3OracleWrapper.PairOracleData memory od = _pair(1e18, 1e18 * 1e18 + 1);
        uint256 value = wrapper.getTokenPrice(od, _position());
        uint256 midRange = wrapper.getTokenPriceCorrect(od, _position());
        assertEq(value, (uint256(LIQUIDITY) * (1e36 + 1)) / 1e18, "valued with the token1 leg");
        assertGt(value, 1e24 * 1000, "far above the vulnerable 1e24");
        assertGe(value, midRange, "not under the mid-range reference");
        console2.log("patched value", value);
        console2.log("mid-range reference", midRange);

        // A lender holding debt just above the vulnerable value (1e24 + 1) can no longer
        // liquidate the position.
        health.setDebt(1e24 + 1);
        assertFalse(health.tryLiquidate(od, _position()), "tryLiquidate refuses");
        assertFalse(health.liquidated(), "still not liquidated");
    }

    /// The patched formula still prices ordinary pairs as before and keeps a nonzero
    /// price for pairs whose ratio exceeds the old 1e18 limit.
    function test_patched_ordinaryAndWidePairsStillPriced() public {
        UniswapV3OracleWrapper wrapper = new UniswapV3OracleWrapper();
        HealthCheck health = new HealthCheck(wrapper);

        // Equal prices ($1 / $1): sqrt(1e36) * 2**96 / 1e18 = 2**96 (price 1, same as the
        // old formula's sqrt(1e18) * 2**96 / 1e9). With the PoC's tick stand-ins the
        // position is valued on the token1 leg: 1e24 units at $1.
        assertEq(wrapper.getTokenPrice(_pair(1e18, 1e18), _position()), uint256(LIQUIDITY), "1:1 pair");

        // WETH ($1300) / BTT ($0.00000068), the report's example of an ordinary pair.
        uint256 wethBtt = wrapper.getTokenPrice(_pair(1300e18, 680_000_000_000), _position());
        assertEq(wethBtt, (uint256(LIQUIDITY) * 680_000_000_000) / 1e18, "WETH/BTT pair");

        // token1 priced 1e30 times token0: beyond the old 1e18 limit, still a nonzero price,
        // so the position keeps its token1 value instead of collapsing to token0-only.
        uint256 wide = wrapper.getTokenPrice(_pair(1e6, 1e36), _position());
        assertEq(wide, (uint256(LIQUIDITY) * 1e36) / 1e18, "1e30 ratio still valued on token1");

        // A position worth more than its debt is not liquidatable.
        health.setDebt(wide / 2);
        assertFalse(health.tryLiquidate(_pair(1e6, 1e36), _position()), "healthy, not liquidated");
        health.setDebt(wide + 1);
        assertTrue(health.tryLiquidate(_pair(1e6, 1e36), _position()), "underwater, liquidated");
    }
}
