// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's synthetic file (patch/fix.diff): OracleLess.createOrder()
// pulls tokenIn from msg.sender instead of the caller-chosen recipient, the fix Oku
// shipped in gfx-labs/oku-custom-order-types PR #1. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens.sol";

/// An honest swap venue for the functionality test: takes the approved tokenIn and pays
/// tokenOut 1:1 from its own inventory.
contract FairSwapper {
    function swap(IERC20 tokenIn, IERC20 tokenOut, uint256 amountIn) external {
        tokenIn.transferFrom(msg.sender, address(this), amountIn); // msg.sender == OracleLess
        tokenOut.transfer(msg.sender, amountIn);
    }
}

// Patch verification for finding 44378 (OracleLess pulls order tokens from the recipient).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens_exp.sol.
//
// Run offline: forge test --offline -vv
contract RecipientTransferFromPatchTest is Test {
    /// Same attack, patched OracleLess: createOrder() now pulls the 100e18 from the
    /// attacker (who has none and no allowance), so the order is never created and the
    /// victim keeps its tokens and its untouched allowance.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        OracleLess oracleLess = exploit.oracleLess();
        SynthToken tokenIn = exploit.tokenIn();
        address victim = address(exploit.victim());
        assertEq(tokenIn.balanceOf(victim), 100e18, "setup: victim holds 100e18");
        assertEq(tokenIn.allowance(victim, address(oracleLess)), 100e18, "setup: residual approval");

        // transferFrom(exploit -> OracleLess, 100e18) underflows the attacker's zero allowance.
        vm.expectRevert(stdError.arithmeticError);
        exploit.run();

        assertEq(tokenIn.balanceOf(victim), 100e18, "victim keeps its 100e18");
        assertEq(tokenIn.allowance(victim, address(oracleLess)), 100e18, "victim allowance untouched");
        assertEq(tokenIn.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 0, "no escrow was created");
        assertEq(oracleLess.getPendingOrders().length, 0, "no order exists");
    }

    /// Honest flow still works: the creator funds its own order (even when it names a
    /// different recipient), the order fills at a fair price and the recipient is paid.
    function test_patched_createAndFillOrderStillWorks() public {
        AutomationMaster master = new AutomationMaster();
        OracleLess oracleLess = new OracleLess(master, IPermit2(address(0)));
        SynthToken tokenIn = new SynthToken("Valuable", "VAL");
        SynthToken tokenOut = new SynthToken("Other", "OTH");
        FairSwapper swapper = new FairSwapper();
        address creator = address(0xC0FFEE);
        address recipient = address(0xBEEF);

        tokenIn.mint(creator, 50e18);
        tokenIn.mint(recipient, 70e18); // the recipient's own tokens must not be touched
        tokenOut.mint(address(swapper), 50e18);
        vm.prank(recipient);
        tokenIn.approve(address(oracleLess), type(uint256).max); // even a max approval is safe now

        vm.startPrank(creator);
        tokenIn.approve(address(oracleLess), 50e18);
        uint96 orderId = oracleLess.createOrder(tokenIn, tokenOut, 50e18, 49e18, recipient, 0, false, "");
        vm.stopPrank();

        assertEq(tokenIn.balanceOf(creator), 0, "creator funded its own order");
        assertEq(tokenIn.balanceOf(recipient), 70e18, "recipient's tokens untouched");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 50e18, "escrow holds the order");

        oracleLess.fillOrder(
            0, orderId, address(swapper), abi.encodeCall(FairSwapper.swap, (tokenIn, tokenOut, 50e18))
        );

        assertEq(tokenOut.balanceOf(recipient), 50e18, "recipient received tokenOut");
        assertEq(tokenIn.balanceOf(address(swapper)), 50e18, "swap venue got tokenIn");
        assertEq(tokenIn.balanceOf(address(oracleLess)), 0, "escrow settled");
        assertEq(oracleLess.getPendingOrders().length, 0, "order filled");
    }

    /// Cancelling still refunds the escrow to the order's recipient (its owner).
    function test_patched_cancelRefundsRecipient() public {
        AutomationMaster master = new AutomationMaster();
        OracleLess oracleLess = new OracleLess(master, IPermit2(address(0)));
        SynthToken tokenIn = new SynthToken("Valuable", "VAL");
        SynthToken tokenOut = new SynthToken("Other", "OTH");
        address user = address(0xA11CE);

        tokenIn.mint(user, 10e18);
        vm.startPrank(user);
        tokenIn.approve(address(oracleLess), 10e18);
        uint96 orderId = oracleLess.createOrder(tokenIn, tokenOut, 10e18, 1, user, 0, false, "");
        assertEq(tokenIn.balanceOf(user), 0, "escrowed");
        oracleLess.cancelOrder(orderId);
        vm.stopPrank();

        assertEq(tokenIn.balanceOf(user), 10e18, "refunded on cancel");
        assertEq(oracleLess.getPendingOrders().length, 0, "order removed");
    }
}
