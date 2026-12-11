// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): buyPasses no longer pays the
// referral the buyer passes in; it pays the referralAddress set by the admin through
// setReferralAddress (Shieldify's recommendation for H-01). Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import {Passes, Receiver, Exploit} from "../patch/src/test/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals.sol";

// Patch verification for finding 45971 (buyer-chosen referral paid out of the protocol fee).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45971PatchTest is Test {
    /// Same attack, patched Passes: the buyer's own referral is ignored, so no referral fee
    /// leaves the protocol fee and the Exploit's own check that it stole 0.01 ETH reverts.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 2 ether);
        Exploit e = new Exploit();
        Passes passes = e.passes();
        assertEq(passes.referralAddress(), address(0), "setup: no admin-set referral");

        vm.expectRevert(bytes("stole 0.01 ETH of protocol fee"));
        e.run{value: 1 ether}();

        // The attack transaction reverted; nothing reached the buyer's referral.
        assertEq(address(e.referral()).balance, 0, "buyer referral got nothing");
        assertEq(address(e.treasury()).balance, 0, "reverted: no funds moved");
        assertEq(address(this).balance, 2 ether, "buyer keeps the 1 ETH");

        // The same buy outside the Exploit's require: the treasury gets the full 0.05 ETH.
        passes.buyPasses{value: 1 ether}(address(e.manager()), 1, 100, address(e.referral()));
        assertEq(address(e.referral()).balance, 0, "buyer-supplied referral still unpaid");
        assertEq(address(e.treasury()).balance, 0.05 ether, "treasury gets the full protocol fee");
        assertEq(address(e.manager()).balance, 0.05 ether, "manager fee unchanged");
    }

    /// Referrals still work when the admin sets one: the admin-set partner gets 0.01 ETH of the
    /// protocol fee, whatever address the buyer passes, and only the owner can set it.
    function test_patched_adminSetReferralIsPaid() public {
        Receiver treasury = new Receiver();
        Receiver manager = new Receiver();
        Receiver partner = new Receiver();
        Receiver buyerPick = new Receiver();
        Passes passes = new Passes(address(treasury), address(manager)); // this test is the owner

        address stranger = address(0xBEEF);
        vm.prank(stranger);
        vm.expectRevert(bytes("not owner"));
        passes.setReferralAddress(stranger);

        passes.setReferralAddress(address(partner));
        assertEq(passes.referralAddress(), address(partner), "admin set the referral");

        address buyer = address(0xB0B);
        vm.deal(buyer, 1 ether);
        vm.prank(buyer);
        passes.buyPasses{value: 1 ether}(address(manager), 1, 100, address(buyerPick));

        assertEq(address(partner).balance, 0.01 ether, "admin-set referral paid");
        assertEq(address(buyerPick).balance, 0, "buyer-supplied referral ignored");
        assertEq(address(treasury).balance, 0.04 ether, "protocol fee net of referral");
        assertEq(address(manager).balance, 0.05 ether, "manager fee");
    }
}
