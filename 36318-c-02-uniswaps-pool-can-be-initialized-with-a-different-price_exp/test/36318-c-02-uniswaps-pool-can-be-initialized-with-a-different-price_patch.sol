// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// SeriousMarketProtocol2.createPoolAndAddLiquidity() no longer skips initialization
// when the pool is already initialized; it always calls pool.initialize(NORMAL_PRICE),
// which reverts "AI" if someone else initialized the pool first (Pashov C-02
// recommendation: remove the pool-existence check). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.sol";

// Patch verification for finding 36318 (Serious C-02, pool pre-initialized at a skewed price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price_exp.sol.
//
// Run offline: forge test --offline -vv
contract SeriousSkewedPricePatchTest is Test {
    /// Same attack, patched market: the attacker's pre-initialization makes the market's
    /// own initialize() revert, so no liquidity is added at the skewed price and there is
    /// no WETH in the pool for the attacker's 1-token swap to drain.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken weth = e.weth();
        MockToken token = e.token();
        SkewablePool pool = e.pool();
        address market = address(e.market());

        vm.expectRevert(bytes("AI"));
        e.run();

        // The market keeps all of its target liquidity; the pool holds nothing.
        assertEq(weth.balanceOf(market), 10 ether, "market keeps its 10 WETH");
        assertEq(token.balanceOf(market), 1_000_000e18, "market keeps its 1M tokens");
        assertEq(weth.balanceOf(address(pool)), 0, "no WETH deposited at the skewed price");
        // The attacker drained nothing and still holds just its 1 token.
        assertEq(weth.balanceOf(address(e)), 0, "attacker got no WETH");
        assertEq(e.wethDrained(), 0, "nothing drained");
        assertEq(token.balanceOf(address(e)), 1e18, "attacker still holds its 1 token");
    }

    /// Honest launch still works: with no front-run, the market initializes the pool at
    /// its intended 1:1 price, adds liquidity, and a 1-token swap pays the fair 1 WETH.
    function test_patched_honestLaunchAddsLiquidityAtIntendedPrice() public {
        MockToken token = new MockToken();
        MockToken weth = new MockToken();
        SkewablePool pool = new SkewablePool(token, weth);
        SeriousMarketProtocol2 market = new SeriousMarketProtocol2(pool, token, weth);

        weth.mint(address(market), 10 ether);
        token.mint(address(market), 1_000_000e18);
        token.mint(address(this), 1e18);

        (uint256 tUsed, uint256 wUsed) = market.createPoolAndAddLiquidity();
        assertTrue(pool.initialized(), "pool initialized by the market");
        assertEq(pool.priceWethPerToken(), market.NORMAL_PRICE(), "price is the market's own");
        assertEq(wUsed, 10 ether, "10 WETH added");
        assertEq(tUsed, 10 ether, "10 tokens added at 1:1");
        assertEq(weth.balanceOf(address(pool)), 10 ether, "pool WETH reserve");

        token.approve(address(pool), 1e18);
        uint256 before = weth.balanceOf(address(this));
        pool.swap(address(this), 1e18);
        assertEq(weth.balanceOf(address(this)) - before, 1e18, "1 token in -> 1 WETH out");
    }

    /// A second launch call cannot silently add liquidity to an already-initialized pool.
    function test_patched_secondLaunchReverts() public {
        MockToken token = new MockToken();
        MockToken weth = new MockToken();
        SkewablePool pool = new SkewablePool(token, weth);
        SeriousMarketProtocol2 market = new SeriousMarketProtocol2(pool, token, weth);
        weth.mint(address(market), 20 ether);
        token.mint(address(market), 2_000_000e18);

        market.createPoolAndAddLiquidity();
        vm.expectRevert(bytes("AI"));
        market.createPoolAndAddLiquidity();
        assertEq(weth.balanceOf(address(market)), 10 ether, "second 10 WETH stays in the market");
    }
}
