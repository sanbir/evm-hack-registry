// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched ShortExitManager (patch/fix.diff): exitShort cancels the order
// linked to the ShortRecord and returns its reserved margin before matching
// the buyback, as DittoETH's checkCancelShortOrder does. The Exploit and the
// require()s in run() are unchanged.
import "../patch/src/test/27476-users-can-loose-collateral-when-exiting-a-short-codehawks-di.sol";

// The control (the self-match deletes the record and strands 150 on the
// original code) is test/27476-users-can-loose-collateral-when-exiting-a-short-codehawks-di_exp.sol.
// Both files define the same contract names, so they cannot be imported together.
//
// Run offline:
//   forge test --offline -vv
contract DittoExitShortSelfMatchPatchTest is Test {
    /// Same attack, patched manager. run() hints the caller's own resting
    /// order. That order is cancelled first, so the match reverts and the
    /// 300 deposit is not reduced to a 150 withdrawal.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        ShortExitManager sm = e.sm();
        Actor sender = e.sender();

        vm.expectRevert(bytes("order not active"));
        e.run();

        assertEq(token.balanceOf(address(sm)), 0, "reverted run left nothing in the manager");
        assertEq(token.balanceOf(address(sender)), 0, "reverted run left the sender empty");
        assertEq(e.withdrawnAfterExit(), 0, "no withdrawal recorded");
        assertEq(e.ethEscrowedAfterExit(), 0, "no escrow snapshot recorded");

        // Same calls, state kept: the self-match exit reverts and the position
        // is unchanged. Collateral 150 stays on the record; the resting 50
        // still accounts for the other 150. Nothing is disbursed or deleted.
        sender.deposit(300);
        (uint256 shortId, uint256 restingId) = sender.createLimitShort(100, 50, 1);
        vm.expectRevert(bytes("order not active"));
        sender.exitShort(shortId, 50, 1, restingId);

        assertEq(token.balanceOf(address(sm)), 300, "the 300 deposit is still in the manager");
        assertEq(sm.ethEscrowed(address(sender)), 0, "stale 150 was not disbursed");
        _assertRecordIntact(sm, shortId);
        _assertOrderStillResting(sm, restingId, shortId);
        console2.log("manager balance after reverted self-match exit", token.balanceOf(address(sm)));
    }

    /// A partial short can still be fully exited against someone else's order.
    /// The linked resting order is cancelled and its 150 margin is returned,
    /// then the 150 already on the record is disbursed. Sender withdraws 300.
    function test_patched_partialShortExitReturnsFullMargin() public {
        MockToken token = new MockToken();
        ShortExitManager sm = new ShortExitManager(token);
        Actor sender = new Actor(token, sm);
        sender.deposit(300);
        (uint256 shortId, uint256 restingId) = sender.createLimitShort(100, 50, 1);
        assertEq(sm.ethEscrowed(address(sender)), 0, "full margin locked");

        Actor other = new Actor(token, sm);
        other.deposit(300);
        (, uint256 otherResting) = other.createLimitShort(50, 0, 1);

        sender.exitShort(shortId, 50, 1, otherResting);

        assertEq(sm.ethEscrowed(address(sender)), 300, "reserved 150 plus record 150");
        (,,, bool exists) = sm.shortRecords(shortId);
        assertFalse(exists, "full exit deleted the record");
        (, uint256 ercAmount,,, bool active) = sm.shorts(restingId);
        assertFalse(active, "linked order cancelled");
        assertEq(ercAmount, 0, "linked order size cleared");

        sender.withdraw(300);
        assertEq(token.balanceOf(address(sender)), 300, "sender recovered the whole deposit");
        assertEq(token.balanceOf(address(sm)), 300, "only the counterparty's deposit remains");
        console2.log("sender balance after honest partial-short exit", token.balanceOf(address(sender)));
        console2.log("manager balance after honest partial-short exit", token.balanceOf(address(sm)));
    }

    /// A fully filled short has no linked order. Exiting it against another
    /// user's order still disburses the 150 of collateral on the record.
    function test_patched_fullShortExitDisbursesCollateral() public {
        MockToken token = new MockToken();
        ShortExitManager sm = new ShortExitManager(token);
        Actor sender = new Actor(token, sm);
        sender.deposit(500);
        (uint256 shortId, uint256 restingId) = sender.createLimitShort(50, 50, 1);
        assertEq(restingId, 0, "fully filled short leaves no resting order");
        (, uint256 debt, uint256 collateral,) = sm.shortRecords(shortId);
        assertEq(debt, 50);
        assertEq(collateral, 150);

        Actor other = new Actor(token, sm);
        other.deposit(500);
        (, uint256 otherResting) = other.createLimitShort(50, 0, 1);

        uint256 escrowedBefore = sm.ethEscrowed(address(sender));
        sender.exitShort(shortId, 50, 1, otherResting);
        uint256 increase = sm.ethEscrowed(address(sender)) - escrowedBefore;
        assertEq(increase, 150, "snapshot collateral disbursed");
        (,,, bool exists) = sm.shortRecords(shortId);
        assertFalse(exists, "record deleted");
        console2.log("escrow increase on full exit without a self-match", increase);
    }

    function _assertRecordIntact(ShortExitManager sm, uint256 shortId) internal view {
        (, uint256 debt, uint256 collateral, bool exists) = sm.shortRecords(shortId);
        assertTrue(exists, "short record still exists");
        assertEq(debt, 50, "debt unchanged");
        assertEq(collateral, 150, "record collateral unchanged");
        console2.log("record collateral after reverted self-match exit", collateral);
    }

    function _assertOrderStillResting(ShortExitManager sm, uint256 restingId, uint256 shortId) internal view {
        (, uint256 ercAmount,, uint256 linked, bool active) = sm.shorts(restingId);
        assertTrue(active, "resting order still on the book");
        assertEq(ercAmount, 50, "resting size unchanged");
        assertEq(linked, shortId);
        console2.log("resting order amount after reverted self-match exit", ercAmount);
    }
}
