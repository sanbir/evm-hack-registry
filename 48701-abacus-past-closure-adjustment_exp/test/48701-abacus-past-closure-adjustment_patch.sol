// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff). The reduced model gains the Vault
// bookkeeping it collapsed (numbered closures with their epoch and loss, the trader's
// startEpoch..unlockEpoch position, adjustments owed since the purchase, sell) and the fix:
// adjustTicketInfo rejects a closure from before the position started. The Exploit and the
// attack it runs are byte-for-byte the vulnerable file's.
import "../patch/src/test/48701-abacus-past-closure-adjustment.sol";

// Patch verification for finding 48701 (Abacus Vault: adjustTicketInfo counts a closure from
// before the trader's startEpoch as an adjustment without applying any loss, so past closures can
// stand in for loss-making closures the trader owes).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48701-abacus-past-closure-adjustment_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48701PatchTest is Test {
    /// Same attack, patched contract: NFT 1 closes in epoch 7 (closure #2, loss 10, owed by the
    /// trader); the exploit then tries to settle it with closure #1 from epoch 3, before the
    /// position started. The adjustment reverts, so the owed closure stays unsettled.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.trader(), address(e), "the exploit holds the position");
        assertEq(v.closures(), 1, "closure #1 happened before the purchase");
        assertEq(v.epochOfClosure(1), 3, "closure #1 in epoch 3");
        assertEq(v.startEpoch(), 6, "position starts in epoch 6");
        assertEq(v.adjustmentsDue(), 0, "nothing owed at purchase");

        vm.expectRevert(bytes("past closure"));
        e.attack();

        assertFalse(e.success(), "attack did not complete");
        assertEq(v.adjustment(), 0, "no adjustment counted");
        assertEq(v.value(), 100, "position value unchanged");
        assertEq(v.closures(), 1, "whole attack rolled back");
        console2.log("patched: adjustment after attack =", v.adjustment());

        // The past closure cannot be used on its own either, even with a closure owed.
        v.close(1); // closure #2, epoch 7, loss 10
        assertEq(v.adjustmentsDue(), 1, "closure #2 is owed");
        vm.expectRevert(bytes("past closure"));
        v.adjustTicketInfo(1);
        assertEq(v.adjustment(), 0, "still nothing counted");
        assertEq(v.value(), 100, "loss of closure #2 still pending");
    }

    /// Honest flow: the trader adjusts for the in-range closure it owes, takes the loss and sells
    /// at the adjusted value; selling before adjusting reverts.
    function test_patched_inRangeAdjustmentAndSellStillWork() public {
        Vulnerable v = new Vulnerable(); // this test contract is the trader (epochs 6..10, value 100)
        v.close(1); // closure #2 in epoch 7, loss 10
        assertEq(v.adjustmentsDue(), 1);

        vm.expectRevert(bytes("adjust first"));
        v.sell();

        v.adjustTicketInfo(2);
        assertEq(v.adjustment(), 1, "one adjustment counted");
        assertEq(v.value(), 90, "loss of closure #2 applied");

        uint256 paid = v.sell();
        assertEq(paid, 90, "sells at the adjusted value");
        assertEq(v.value(), 0);
        console2.log("patched: honest trader sells for", paid);
    }
}
