// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FuroStream.updateStream
// deposits the top-up to address(this), the change Sushi shipped in furo PR 14
// (0282cc2) and kept in PR 16. Everything else is the vulnerable file, including
// Exploit and the payRecipient=false control branch.
import "../patch/src/test/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime.sol";

// Patch verification for finding 19585 (updateStream pays the top-up to the recipient).
// The control (the raid happens on the original code) is the PoC's own test,
// test/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19585PatchTest is Test {
    /// Same run, patched stream: the top-up is held by the contract and withdraw
    /// returns it, so the exploit's check for a 600 escrow reverts. Completing the
    /// same top-up and withdraw without that check leaves the other 1000 in place.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        FuroStream stream = e.stream();

        vm.expectRevert(bytes("victim escrow was not raided"));
        e.run();

        uint256 escrowAfterRevert = token.balanceOf(address(stream));
        assertEq(escrowAfterRevert, 1000 ether, "victim escrow intact");
        assertEq(token.balanceOf(address(e.control())), 1000 ether, "control escrow intact");
        assertEq(token.balanceOf(address(e)), 800 ether, "caller kept both top-ups");
        assertEq(stream.depositedShares(), 0, "top-up rolled back");
        assertEq(e.stolen(), 0, "nothing recorded as stolen");
        assertEq(e.victimLeft(), 0, "victimLeft rolled back");

        vm.startPrank(address(e));
        token.approve(address(stream), 400 ether);
        uint256 credited = stream.updateStream(400 ether);
        uint256 before = token.balanceOf(address(e));
        stream.withdraw();
        vm.stopPrank();

        uint256 returned = token.balanceOf(address(e)) - before;
        assertEq(credited, 400 ether, "shares credited");
        assertEq(returned, 400 ether, "withdraw returns the deposit");
        assertEq(token.balanceOf(address(e)), 800 ether, "caller net zero");
        assertEq(token.balanceOf(address(stream)), 1000 ether, "other escrow kept");
        assertEq(stream.depositedShares(), 0, "shares cleared");
        assertEq(token.balanceOf(address(e.control())), 1000 ether, "control still untouched");

        console2.log("patched escrow after rolled-back run");
        console2.log(escrowAfterRevert);
        console2.log("honest withdraw returned");
        console2.log(returned);
        console2.log("escrow left");
        console2.log(token.balanceOf(address(stream)));
    }

    /// An honest top-up from a sender who is not the recipient is held by the
    /// contract until withdraw. The recipient's balance does not move at update
    /// time, and the other depositor's 1000 stays. The payRecipient=false branch
    /// escrows the same way.
    function test_patched_topUpIsHeldUntilWithdraw() public {
        MockERC20 token = new MockERC20();
        address sender = address(0xB0B);
        address recipient = address(0xA11CE);
        FuroStream stream = new FuroStream(token, recipient, true);
        token.mint(address(stream), 1000 ether);
        token.mint(sender, 400 ether);

        vm.startPrank(sender);
        token.approve(address(stream), 400 ether);
        uint256 credited = stream.updateStream(400 ether);
        vm.stopPrank();

        assertEq(credited, 400 ether, "credited");
        assertEq(stream.depositedShares(), 400 ether, "shares");
        assertEq(token.balanceOf(address(stream)), 1400 ether, "top-up held");
        assertEq(token.balanceOf(sender), 0, "sender paid in");
        assertEq(token.balanceOf(recipient), 0, "recipient not paid at update");

        stream.withdraw();

        assertEq(token.balanceOf(recipient), 400 ether, "withdraw pays the recipient");
        assertEq(token.balanceOf(sender), 0, "sender stays paid in");
        assertEq(token.balanceOf(address(stream)), 1000 ether, "other escrow kept");
        assertEq(stream.depositedShares(), 0, "cleared");
        uint256 paidToRecipient = token.balanceOf(recipient);

        FuroStream control = new FuroStream(token, recipient, false);
        token.mint(address(control), 1000 ether);
        token.mint(sender, 400 ether);
        vm.startPrank(sender);
        token.approve(address(control), 400 ether);
        control.updateStream(400 ether);
        assertEq(token.balanceOf(recipient), paidToRecipient, "control update does not pay the recipient");
        assertEq(token.balanceOf(address(control)), 1400 ether, "control holds the top-up");
        control.withdraw();
        vm.stopPrank();

        assertEq(token.balanceOf(recipient), 800 ether, "control withdraw pays the second 400");
        assertEq(token.balanceOf(sender), 0, "sender paid the second top-up");
        assertEq(token.balanceOf(address(control)), 1000 ether, "control escrow kept");
        console2.log("recipient after honest withdraw");
        console2.log(paidToRecipient);
        console2.log("other escrow");
        console2.log(token.balanceOf(address(stream)));
    }
}
