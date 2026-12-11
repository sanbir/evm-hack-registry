// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MarginTradingHookVuln.updateOrder
// now requires `order.initPosId == initPosId`, the ownership check cancelOrder already
// performs (finding #30257's recommended mitigation). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/30257-h-01-margintradinghookupdateorder-lacks-access-control-code4.sol";

// Patch verification for finding #30257 (MarginTradingHook#updateOrder lacks access control).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30257-h-01-margintradinghookupdateorder-lacks-access-control-code4_exp.sol.
//
// Run offline: forge test --offline -vv
contract UpdateOrderAccessControlPatchTest is Test {
    uint256 constant POS_ID = 1;
    address constant WETH = address(0x111);
    uint256 constant TRIGGER_E36 = 1500e18;
    uint256 constant LIMIT_E36 = 1350e18;
    uint256 constant COLL_AMT = 10_000e18;

    /// Same attack, patched hook: Bob's updateOrder on Alice's order reverts with
    /// INVALID_INPUT, so run() reverts and nothing it did is kept.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MarginTradingHookVuln hook = exploit.hook();

        vm.expectRevert(bytes("INVALID_INPUT"));
        exploit.run();

        // The whole run() is rolled back: no order was rewritten (none exists).
        assertEq(hook.lastOrderId(), 0, "run rolled back");
        assertEq(exploit.aliceOrderId(), 0, "run rolled back");
    }

    /// The attack step by step, so Alice's order survives the rejected call and can be
    /// checked field by field: Bob cannot rewrite it, and it keeps Alice's values.
    function test_patched_crossOwnerUpdateRejected_orderIntact() public {
        MarginTradingHookVuln hook = new MarginTradingHookVuln();
        UserWallet alice = new UserWallet(hook);
        UserWallet bob = new UserWallet(hook);

        alice.openPos(POS_ID);
        uint256 orderId = alice.addStopLossOrder(POS_ID, TRIGGER_E36, WETH, LIMIT_E36, COLL_AMT);
        bob.openPos(POS_ID);

        vm.expectRevert(bytes("INVALID_INPUT"));
        bob.updateOrder(POS_ID, orderId, 1, address(0xdead), LIMIT_E36, 1);

        MarginTradingHookVuln.Order memory order = hook.getOrder(orderId);
        assertEq(order.initPosId, 1, "still Alice's position");
        assertEq(order.triggerPrice_e36, TRIGGER_E36, "trigger unchanged");
        assertEq(order.tokenOut, WETH, "payout token unchanged");
        assertEq(order.limitPrice_e36, LIMIT_E36, "limit unchanged");
        assertEq(order.collAmt, COLL_AMT, "collAmt unchanged");
        assertEq(order.status, 1, "still Active");
    }

    /// Honest flow: the order's owner can still update her own order, and cancel it.
    function test_patched_ownerCanUpdateOwnOrder() public {
        MarginTradingHookVuln hook = new MarginTradingHookVuln();
        UserWallet alice = new UserWallet(hook);
        UserWallet bob = new UserWallet(hook);

        alice.openPos(POS_ID);
        bob.openPos(POS_ID);
        uint256 orderId = alice.addStopLossOrder(POS_ID, TRIGGER_E36, WETH, LIMIT_E36, COLL_AMT);

        alice.updateOrder(POS_ID, orderId, 1400e18, WETH, 1300e18, 5_000e18);

        MarginTradingHookVuln.Order memory order = hook.getOrder(orderId);
        assertEq(order.initPosId, 1, "Alice's position");
        assertEq(order.triggerPrice_e36, 1400e18, "trigger updated");
        assertEq(order.limitPrice_e36, 1300e18, "limit updated");
        assertEq(order.collAmt, 5_000e18, "collAmt updated");
        assertEq(order.tokenOut, WETH, "tokenOut");
        assertEq(order.status, 1, "still Active");

        alice.cancelOrder(POS_ID, orderId);
        assertEq(hook.getOrder(orderId).status, 2, "cancelled by its owner");

        // Once cancelled the order can no longer be updated, by anyone.
        vm.expectRevert(bytes("INVALID_INPUT"));
        alice.updateOrder(POS_ID, orderId, 1400e18, WETH, 1300e18, 5_000e18);
    }
}
