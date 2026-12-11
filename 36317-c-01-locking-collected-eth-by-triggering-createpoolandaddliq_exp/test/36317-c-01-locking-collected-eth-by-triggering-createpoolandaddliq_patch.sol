// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// SeriousMarketProtocol.createPoolAndAddLiquidity() now reverts with "Already disabled"
// when the token's trading was already disabled, i.e. when its pool was already created
// (Pashov Audit Group's recommendation for C-01). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/36317-c-01-locking-collected-eth-by-triggering-createpoolandaddliq.sol";

// Patch verification for finding 36317 (Serious, C-01: createPoolAndAddLiquidity can be
// triggered twice for the same token, spending other tokens' collected ETH).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/36317-c-01-locking-collected-eth-by-triggering-createpoolandaddliq_exp.sol
// (test_second_pool_creation_locks_other_tokens_eth).
//
// Run offline: forge test --offline -vv
contract SeriousDoubleLiquidityPatchTest is Test {
    /// Same attack, patched market: the second createPoolAndAddLiquidity(attackerToken)
    /// reverts, which unwinds the whole run(). The victim's 10 ETH is never spent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 20 ether);
        SeriousMarketProtocol market = e.market();
        MockWETH weth = e.weth();

        vm.expectRevert(bytes("Already disabled"));
        e.run();

        // run() reverted as a whole: no ETH left the attacker and none was pooled.
        assertEq(address(e).balance, 20 ether, "attacker's ETH returned by the revert");
        assertEq(address(market).balance, 0, "nothing was pooled");
        assertEq(weth.balanceOf(address(market)), 0, "no WETH minted for any pool");
        assertFalse(e.attackerPoolCreatedTwice(), "second pool creation did not happen");
    }

    /// Same steps outside the Exploit, so the state after the blocked second call can be
    /// checked: the victim's 10 ETH stays in the market and the victim token's own pool
    /// creation goes through with it.
    function test_patched_secondCallRevertsAndVictimKeepsItsEth() public {
        vm.deal(address(this), 20 ether);
        (SeriousMarketProtocol market, MockWETH weth,, MockERC20 attackerToken, MockERC20 victimToken) = _deploy();

        market.buyToken{value: 10 ether}(address(attackerToken), 1_000_000e18);
        market.buyToken{value: 10 ether}(address(victimToken), 1_000_000e18);
        assertEq(address(market).balance, 20 ether, "shared pot holds both contributions");

        market.createPoolAndAddLiquidity(address(attackerToken));
        assertEq(address(market).balance, 10 ether, "only the attacker's 10 ETH was pooled");

        attackerToken.mint(address(market), 1_000_000e18); // the donation from the PoC
        vm.expectRevert(bytes("Already disabled"));
        market.createPoolAndAddLiquidity(address(attackerToken));
        assertEq(address(market).balance, 10 ether, "victim's 10 ETH untouched");

        market.createPoolAndAddLiquidity(address(victimToken));
        assertEq(address(market).balance, 0, "victim's ETH went into the victim's own pool");
        assertEq(weth.balanceOf(address(market)), 20 ether, "exactly two pools funded, 10 ETH each");
    }

    /// Honest flow: a fully funded token creates its pool once; trading is then disabled,
    /// further buys are rejected, and a not-yet-funded token cannot create a pool.
    function test_patched_poolCreationStillWorks() public {
        vm.deal(address(this), 10 ether);
        (SeriousMarketProtocol market, MockWETH weth, MockUniswapFactory factory, MockERC20 token, MockERC20 other) =
            _deploy();

        vm.expectRevert(bytes("Not enough tokens sold to create pool"));
        market.createPoolAndAddLiquidity(address(token));

        market.buyToken{value: 10 ether}(address(token), 1_000_000e18);
        assertEq(token.balanceOf(address(this)), 1_000_000e18, "buyer received the tokens");

        address pool = market.createPoolAndAddLiquidity(address(token));
        assertTrue(pool != address(0), "pool created");
        assertEq(factory.getPool(address(token)), pool, "factory records the pool");
        assertEq(weth.balanceOf(address(market)), 10 ether, "10 ETH wrapped for the pool");
        assertEq(address(market).balance, 0, "collected ETH used");

        (,, bool tradingEnabled) = market.tokenDatas(address(token));
        assertFalse(tradingEnabled, "trading disabled after pool creation");
        vm.expectRevert(bytes("Trading not enabled"));
        market.buyToken(address(token), 1);

        // A token that was never funded is unaffected and still tradeable.
        (,, bool otherEnabled) = market.tokenDatas(address(other));
        assertTrue(otherEnabled, "other token still tradeable");
    }

    function _deploy()
        internal
        returns (
            SeriousMarketProtocol market,
            MockWETH weth,
            MockUniswapFactory factory,
            MockERC20 tokenA,
            MockERC20 tokenB
        )
    {
        weth = new MockWETH();
        factory = new MockUniswapFactory();
        MockPositionManager posMgr = new MockPositionManager();
        market = new SeriousMarketProtocol(weth, factory, posMgr);
        tokenA = new MockERC20();
        tokenB = new MockERC20();
        market.createToken(address(tokenA), tokenA);
        market.createToken(address(tokenB), tokenB);
    }
}
