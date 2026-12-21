// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancelUnwinding on
// fromEpoch removes the pending rewardWeightDecreases entry instead of the
// global point's slope, as infiniFi shipped in UnwindingModule. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a.sol";

// Patch verification for finding 55054 (cancelUnwinding on fromEpoch breaks the slope).
// The control (the late cancel locks 800 on the original code) is the PoC's own test,
// test/55054-broken-accounting-when-cancelunwinding-is-called-one-epoch-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55054PatchTest is Test {
    function _start() internal returns (ReceiptToken receipt, UnwindingModule book) {
        receipt = new ReceiptToken();
        book = new UnwindingModule(receipt);
        book.startUnwinding();
        receipt.mint(address(book), book.LOCKED());
    }

    /// Same attack, patched module: settle pays the 800, so run()'s check that
    /// settlement reverted fails and the mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("settle did not revert"));
        e.run();

        assertEq(e.receipt().balanceOf(address(e.book())), 0, "800 not locked");
        assertEq(e.stuck(), 0, "stuck rolled back");
        assertEq(e.paid(), 0, "caller received nothing");
        assertEq(e.book().currentEpoch(), 1, "epoch unchanged");
        assertFalse(e.settleReverted(), "settle flag unchanged");
        (uint32 epoch, uint256 weight, uint256 decrease) = e.book().globalPoint();
        assertEq(epoch, 1, "point epoch");
        assertEq(weight, 3000 ether, "weight unchanged");
        assertEq(decrease, 200 ether, "decrease unchanged");
        console2.log("patched run reverted; module balance");
        console2.log(e.receipt().balanceOf(address(e.book())));
    }

    /// Cancelling on fromEpoch is allowed. The pending slope is cleared and the
    /// global decrease stays 200, so the next epoch's roll (200 - 150) settles the 800.
    function test_patched_cancelOnFromEpochPays800() public {
        (ReceiptToken receipt, UnwindingModule book) = _start();
        book.advanceEpoch();
        assertEq(book.currentEpoch(), 2, "fromEpoch");
        book.cancelUnwinding();

        (uint32 epoch, uint256 weight, uint256 decrease) = book.globalPoint();
        assertEq(epoch, 2, "rolled through epoch 1 only");
        assertEq(decrease, 200 ether, "global decrease not reduced early");
        assertEq(weight, 1800 ether, "user weight removed");
        assertEq(book.rewardWeightDecreases(2), 0, "pending slope cleared");
        assertEq(book.rewardWeightIncreases(6), 0, "ending slope cleared");
        assertEq(book.rewardWeightIncreases(2), 150 ether, "other ending slope remains");

        book.advanceEpoch();
        book.settle(address(this));
        assertEq(receipt.balanceOf(address(this)), 800 ether, "caller paid");
        assertEq(receipt.balanceOf(address(book)), 0, "module empty");
        assertTrue(book.settled(), "settled");
        console2.log("cancel on fromEpoch, decrease kept");
        console2.log(decrease);
        console2.log("paid");
        console2.log(receipt.balanceOf(address(this)));
    }

    /// Cancelling after fromEpoch still removes the slope from the global point,
    /// and a later roll settles the 800.
    function test_patched_cancelAfterFromEpochPays800() public {
        (ReceiptToken receipt, UnwindingModule book) = _start();
        book.advanceEpoch();
        book.advanceEpoch();
        assertEq(book.currentEpoch(), 3, "after fromEpoch");
        book.cancelUnwinding();

        (uint32 epoch, uint256 weight, uint256 decrease) = book.globalPoint();
        assertEq(epoch, 3, "epoch 2 rolled in");
        assertEq(decrease, 50 ether, "slope removed from the point");
        assertEq(weight, 1750 ether, "remaining user weight removed");
        assertEq(book.rewardWeightDecreases(2), 100 ether, "rolled decrease left in place");
        assertEq(book.rewardWeightIncreases(6), 0, "ending slope cleared");

        book.advanceEpoch();
        book.settle(address(this));
        assertEq(receipt.balanceOf(address(this)), 800 ether, "caller paid");
        assertEq(receipt.balanceOf(address(book)), 0, "module empty");
        assertTrue(book.settled(), "settled");
        console2.log("cancel after fromEpoch, decrease");
        console2.log(decrease);
        console2.log("paid");
        console2.log(receipt.balanceOf(address(this)));
    }
}
