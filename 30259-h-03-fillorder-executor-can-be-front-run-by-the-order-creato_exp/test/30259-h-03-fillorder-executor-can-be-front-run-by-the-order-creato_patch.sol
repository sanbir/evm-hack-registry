// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateOrder no longer
// rewrites a live order. It cancels the order and creates a new one with a new id,
// the behaviour INIT shipped as cancelAndCreateNewOrder. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato.sol";

// Patch verification for finding 30259 (INIT Capital H-03: fillOrder executor
// front-run by the order creator changing limitPrice_e36).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato_exp.sol.
//
// Run offline: forge test --offline -vv
contract LimitPriceFrontrunPatchTest is Test {
    uint256 constant POS_ID = 1;
    uint256 constant FAIR_LIMIT_E36 = 1500e36;
    uint256 constant EVIL_LIMIT_E36 = 15000e36;
    uint256 constant FAIR_AMT_OUT = 1500e18;
    uint256 constant EVIL_AMT_OUT = 28500e18;

    MockToken usdc;
    MockToken weth;
    MarginTradingHookVuln hook;
    UserWallet creator;
    UserWallet executor;

    function _deploy() internal {
        usdc = new MockToken("USDC");
        weth = new MockToken("WETH");
        hook = new MarginTradingHookVuln();
        creator = new UserWallet(hook);
        executor = new UserWallet(hook);
        // Same position as the Exploit: long WETH, coll 2e18, repay 1500e18, tokenOut USDC.
        creator.openPos(POS_ID, address(weth), address(usdc), true, address(weth), 2e18, 1500e18);
    }

    /// Same attack, patched hook: the creator's re-price cancels order 1, so the
    /// executor's fillOrder(1) reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken usdc_ = exploit.usdc();
        MarginTradingHookVuln hook_ = exploit.hook();

        vm.expectRevert(bytes("INVALID_INPUT"));
        exploit.run();

        assertEq(usdc_.balanceOf(address(exploit.creator())), 0, "creator received nothing");
        assertEq(usdc_.balanceOf(address(exploit.executor())), 0, "executor paid nothing");
        assertEq(hook_.lastOrderId(), 0, "no order left behind");
    }

    /// The same steps, one call at a time, so the executor's funds persist: the
    /// front-run fill reverts and the executor keeps every USDC.
    function test_patched_frontRunFillRevertsExecutorKeepsFunds() public {
        _deploy();
        uint256 orderId = creator.createOrder(POS_ID, FAIR_LIMIT_E36, address(usdc), FAIR_LIMIT_E36, 1e18);
        usdc.mint(address(executor), EVIL_AMT_OUT);
        executor.approveToken(usdc, address(hook), type(uint256).max);

        // Front-run: the creator re-prices 10x.
        creator.updateOrder(POS_ID, orderId, FAIR_LIMIT_E36, address(usdc), EVIL_LIMIT_E36, 1e18);
        assertEq(hook.getOrder(orderId).status, 2, "old order cancelled");
        assertEq(hook.getOrder(orderId).limitPrice_e36, FAIR_LIMIT_E36, "old order terms unchanged");
        uint256 newId = hook.lastOrderId();
        assertEq(newId, orderId + 1, "re-price is a new order id");
        assertEq(hook.getOrder(newId).limitPrice_e36, EVIL_LIMIT_E36, "new order carries the new price");

        // The executor's pending fill of the order it quoted reverts.
        vm.expectRevert(bytes("INVALID_INPUT"));
        executor.fillOrder(orderId);

        assertEq(usdc.balanceOf(address(executor)), EVIL_AMT_OUT, "executor keeps all 28500 USDC");
        assertEq(usdc.balanceOf(address(creator)), 0, "creator got nothing");
    }

    /// Honest flow still works: an untouched order fills at its fair amtOut, and a
    /// re-priced order can be filled under its new id at the new terms.
    function test_patched_fillAndRepriceStillWork() public {
        _deploy();
        uint256 orderId = creator.createOrder(POS_ID, FAIR_LIMIT_E36, address(usdc), FAIR_LIMIT_E36, 1e18);
        usdc.mint(address(executor), 10_000e18);
        executor.approveToken(usdc, address(hook), type(uint256).max);

        assertEq(executor.fillOrder(orderId), FAIR_AMT_OUT, "fair amtOut");
        assertEq(usdc.balanceOf(address(creator)), FAIR_AMT_OUT, "creator paid 1500");
        assertEq(hook.getOrder(orderId).status, 3, "filled");

        // Second order, re-priced to 2000 before anyone fills it.
        uint256 order2 = creator.createOrder(POS_ID, FAIR_LIMIT_E36, address(usdc), FAIR_LIMIT_E36, 1e18);
        creator.updateOrder(POS_ID, order2, FAIR_LIMIT_E36, address(usdc), 2000e36, 1e18);
        uint256 order3 = hook.lastOrderId();
        assertEq(hook.previewAmtOut(order3), 2500e18, "new order quotes 2*2000-1500");
        assertEq(executor.fillOrder(order3), 2500e18, "executor knowingly fills the new order");
        assertEq(usdc.balanceOf(address(creator)), FAIR_AMT_OUT + 2500e18, "creator paid 1500 + 2500");
        assertEq(usdc.balanceOf(address(executor)), 10_000e18 - 4000e18, "executor paid exactly the quoted amounts");

        // A stranger cannot cancel/re-price someone else's order.
        UserWallet stranger = new UserWallet(hook);
        stranger.openPos(POS_ID, address(weth), address(usdc), true, address(weth), 2e18, 1500e18);
        uint256 order4 = creator.createOrder(POS_ID, FAIR_LIMIT_E36, address(usdc), FAIR_LIMIT_E36, 1e18);
        vm.expectRevert(bytes("INVALID_INPUT"));
        stranger.updateOrder(POS_ID, order4, FAIR_LIMIT_E36, address(usdc), EVIL_LIMIT_E36, 1e18);
        assertEq(hook.getOrder(order4).status, 1, "victim order still active");
    }
}
