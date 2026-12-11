// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's flattened Oku contracts (patch/fix.diff):
// OracleLess._modifyOrder() now requires the order to still be in pendingOrderIds,
// the check Oku shipped for this finding (gfx-labs/oku-custom-order-types commit
// 99cc68e). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same.sol";

// Patch verification for finding 44374 (modifyOrder on a cancelled order pays out
// its escrow a second time). The control (the attack succeeds on the original code)
// is the PoC's own test, test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same_exp.sol.
//
// Run offline: forge test --offline -vv
contract CancelledOrderModifyPatchTest is Test {
    /// Same attack, patched OracleLess: create -> cancel -> modify. The modify call
    /// reverts because the cancelled order is no longer pending, so the whole run()
    /// (including the cancel refund) is rolled back and the honest escrow stays put.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        OracleLess oracleLess = exploit.oracleLess();
        SynthToken tokenIn = exploit.tokenIn();
        assertEq(tokenIn.balanceOf(address(oracleLess)), 1e18, "setup: honest escrow held");
        assertEq(tokenIn.balanceOf(address(exploit)), 1e18, "setup: attacker holds its 1e18");

        vm.expectRevert(bytes("order doesn't exist"));
        exploit.run();

        // No double withdrawal: the attacker still has exactly its own 1e18 and the
        // honest depositor's 1e18 escrow is still in OracleLess.
        assertEq(tokenIn.balanceOf(address(exploit)), 1e18, "attacker gained nothing");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 1e18, "honest escrow intact");
        assertEq(oracleLess.getPendingOrders().length, 1, "honest order still pending");
    }

    /// The same sequence step by step: cancel still refunds the order once, and the
    /// follow-up modifyOrder on the cancelled order now reverts instead of paying again.
    function test_patched_cancelThenModifyReverts() public {
        Exploit exploit = new Exploit();
        OracleLess oracleLess = exploit.oracleLess();
        SynthToken tokenIn = exploit.tokenIn();
        SynthToken tokenOut = exploit.tokenOut();
        address user = address(0xB0B);
        tokenIn.mint(user, 1e18);

        vm.startPrank(user);
        tokenIn.approve(address(oracleLess), type(uint256).max);
        uint96 id = oracleLess.createOrder(tokenIn, tokenOut, 1e18, 0, user, 0, false, "");
        oracleLess.cancelOrder(id);
        assertEq(tokenIn.balanceOf(user), 1e18, "cancel refunds the escrow once");

        vm.expectRevert(bytes("order doesn't exist"));
        oracleLess.modifyOrder(id, tokenOut, 1e18 - 1, 0, user, false, false, "");
        vm.stopPrank();

        assertEq(tokenIn.balanceOf(user), 1e18, "no second refund");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 1e18, "honest escrow intact");
    }

    /// Honest users can still modify their live orders: decrease (partial refund),
    /// increase (more escrow pulled in), then cancel for the remaining amount. The
    /// user's order sits second in pendingOrderIds, behind the honest depositor's.
    function test_patched_modifyPendingOrderStillWorks() public {
        Exploit exploit = new Exploit();
        OracleLess oracleLess = exploit.oracleLess();
        SynthToken tokenIn = exploit.tokenIn();
        SynthToken tokenOut = exploit.tokenOut();
        address user = address(0xCAFE);
        tokenIn.mint(user, 3e18);

        vm.startPrank(user);
        tokenIn.approve(address(oracleLess), type(uint256).max);
        uint96 id = oracleLess.createOrder(tokenIn, tokenOut, 2e18, 0, user, 0, false, "");
        assertEq(oracleLess.pendingOrderIds(1), id, "user order is the 2nd pending order");

        // Decrease by 0.5e18: refunded, amountIn recorded as 1.5e18.
        oracleLess.modifyOrder(id, tokenOut, 0.5e18, 0, user, false, false, "");
        assertEq(tokenIn.balanceOf(user), 1.5e18, "partial refund");
        (,,, uint256 amountIn,,,) = oracleLess.orders(id);
        assertEq(amountIn, 1.5e18, "amountIn after decrease");

        // Increase by 1e18: pulled from the user, amountIn 2.5e18.
        oracleLess.modifyOrder(id, tokenOut, 1e18, 7, user, true, false, "");
        assertEq(tokenIn.balanceOf(user), 0.5e18, "increase pulled 1e18");
        (,,, amountIn,,,) = oracleLess.orders(id);
        assertEq(amountIn, 2.5e18, "amountIn after increase");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 3.5e18, "escrow = honest 1e18 + user 2.5e18");

        // Cancel refunds exactly the current amountIn.
        oracleLess.cancelOrder(id);
        vm.stopPrank();
        assertEq(tokenIn.balanceOf(user), 3e18, "user gets all 3e18 back");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 1e18, "honest escrow untouched");
    }
}
