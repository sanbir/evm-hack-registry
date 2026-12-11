// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateOrder now requires the
// new tokenOut to be the position's baseAsset or quoteAsset, the same check createOrder
// already makes. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c.sol";

// Patch verification for finding 30258 (INIT Capital H-02: updateOrder lets the order
// creator set tokenOut to an arbitrary token). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract TokenOutUpdatePatchTest is Test {
    uint256 constant POS_ID = 1;
    uint256 constant TRIGGER_E36 = 1500e18;
    uint256 constant LIMIT_E36 = 1490e18;
    uint256 constant COLL_AMT = 1e18;
    uint256 constant FILL_AMT = 10e18;

    /// Same attack, patched hook: the front-running updateOrder(tokenOut = WBTC) reverts
    /// with INVALID_INPUT, so the whole run() is rolled back and no WBTC moves.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken wbtc = exploit.wbtc();
        UserWallet creator = exploit.creator();
        UserWallet executor = exploit.executor();

        vm.expectRevert(bytes("INVALID_INPUT"));
        exploit.run();

        assertEq(wbtc.balanceOf(address(creator)), 0, "creator received no WBTC");
        assertEq(wbtc.balanceOf(address(executor)), 0, "executor WBTC never moved (mint rolled back)");
        assertEq(exploit.hook().lastOrderId(), 0, "no order left behind");
    }

    /// The attack's steps one by one with state kept between them: the rewrite to WBTC is
    /// rejected, the order still says USDC, and the executor's fill pays USDC while its
    /// pre-approved WBTC stays untouched.
    function test_patched_frontRunRejected_executorKeepsWbtc() public {
        Exploit exploit = new Exploit();
        MockToken usdc = exploit.usdc();
        MockToken weth = exploit.weth();
        MockToken wbtc = exploit.wbtc();
        MarginTradingHookVuln hook = exploit.hook();
        UserWallet creator = exploit.creator();
        UserWallet executor = exploit.executor();

        creator.openPos(POS_ID, address(weth), address(usdc), true);
        uint256 orderId = creator.createOrder(POS_ID, TRIGGER_E36, address(usdc), LIMIT_E36, COLL_AMT);

        usdc.mint(address(executor), FILL_AMT);
        wbtc.mint(address(executor), FILL_AMT);
        executor.approveToken(usdc, address(hook), type(uint256).max);
        executor.approveToken(wbtc, address(hook), type(uint256).max);

        // The front-run: rewrite tokenOut to WBTC (outside {WETH, USDC}).
        vm.expectRevert(bytes("INVALID_INPUT"));
        creator.updateOrder(POS_ID, orderId, TRIGGER_E36, address(wbtc), LIMIT_E36, COLL_AMT);
        assertEq(hook.getOrder(orderId).tokenOut, address(usdc), "tokenOut still USDC");

        executor.fillOrder(orderId, FILL_AMT);

        assertEq(wbtc.balanceOf(address(executor)), FILL_AMT, "executor keeps all its WBTC");
        assertEq(wbtc.balanceOf(address(creator)), 0, "creator got no WBTC");
        assertEq(usdc.balanceOf(address(executor)), 0, "executor paid in USDC, as the order said");
        assertEq(usdc.balanceOf(address(creator)), FILL_AMT, "creator received the USDC payout");
    }

    /// Honest use still works: the creator can update price, size and switch tokenOut
    /// between the position's own base and quote assets, and the fill pays the new token.
    function test_patched_updateOrderWithinPairStillWorks() public {
        Exploit exploit = new Exploit();
        MockToken usdc = exploit.usdc();
        MockToken weth = exploit.weth();
        MarginTradingHookVuln hook = exploit.hook();
        UserWallet creator = exploit.creator();
        UserWallet executor = exploit.executor();

        creator.openPos(POS_ID, address(weth), address(usdc), true);
        uint256 orderId = creator.createOrder(POS_ID, TRIGGER_E36, address(usdc), LIMIT_E36, COLL_AMT);

        // quote -> base: allowed
        creator.updateOrder(POS_ID, orderId, 1600e18, address(weth), 1590e18, 2e18);
        MarginTradingHookVuln.Order memory o = hook.getOrder(orderId);
        assertEq(o.tokenOut, address(weth), "tokenOut switched to the base asset");
        assertEq(o.triggerPrice_e36, 1600e18, "trigger price updated");
        assertEq(o.limitPrice_e36, 1590e18, "limit price updated");
        assertEq(o.collAmt, 2e18, "coll amount updated");

        // base -> quote: allowed too
        creator.updateOrder(POS_ID, orderId, 1600e18, address(usdc), 1590e18, 2e18);
        assertEq(hook.getOrder(orderId).tokenOut, address(usdc), "tokenOut back to the quote asset");
        creator.updateOrder(POS_ID, orderId, 1600e18, address(weth), 1590e18, 2e18);

        weth.mint(address(executor), FILL_AMT);
        executor.approveToken(weth, address(hook), type(uint256).max);
        executor.fillOrder(orderId, FILL_AMT);

        assertEq(weth.balanceOf(address(creator)), FILL_AMT, "creator received WETH");
        assertEq(weth.balanceOf(address(executor)), 0, "executor paid WETH");
        assertEq(hook.getOrder(orderId).status, 3, "order filled");
    }
}
