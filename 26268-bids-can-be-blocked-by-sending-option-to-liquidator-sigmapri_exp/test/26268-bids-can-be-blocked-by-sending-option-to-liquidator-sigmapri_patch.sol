// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Option26268.transfer
// reverts unless the recipient has set an allowance for the sender, the gate Lyra
// shipped in v2-core PR 263. Everything else is the vulnerable file, including
// executeBid's cash-only check and the Exploit that runs the attack.
import "../patch/src/test/26268-bids-can-be-blocked-by-sending-option-to-liquidator-sigmapri.sol";

// Patch verification for finding 26268 (LYRA-02: one wei of option blocks a bid).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/26268-bids-can-be-blocked-by-sending-option-to-liquidator-sigmapri_exp.sol.
//
// Run offline: forge test --offline -vv
contract OptionDustPatchTest is Test {
    uint256 internal constant N = 1000 ether;
    uint256 internal constant DUST = 1;
    address internal constant LIQUIDATOR = 0x2222222222222222222222222222222222222222;
    address internal constant INSURANCE = 0x9999999999999999999999999999999999999999;

    /// Same attack, patched option: the unapproved push reverts, so run() rolls
    /// back before the shortfall can be paid to the borrower.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("UNAPPROVED"));
        e.run();

        assertEq(e.socialized(), 0, "shortfall not socialized");
        assertEq(e.insuranceGot(), 0, "insurance payout not recorded");
        assertEq(e.funded(), 0, "auction funding rolled back");
        assertEq(e.dustOnBidder(), 0, "dust not recorded");
        assertFalse(e.bidReverted(), "bid flag stays unset");
        console2.log("socialized");
        console2.log(e.socialized());
        console2.log("insurance got");
        console2.log(e.insuranceGot());
    }

    /// A bidder who holds no option still covers the 1000, and a transfer the
    /// recipient approved still lands. An unapproved push does not.
    function test_patched_cleanBidCoversShortfall() public {
        Cash26268 cash = new Cash26268();
        Option26268 option = new Option26268();
        DutchAuction26268 auction = new DutchAuction26268(cash, option);

        cash.mint(address(auction), N);
        auction.fund();
        assertEq(auction.uncovered(), N, "funded");

        option.mint(address(this), DUST);
        vm.expectRevert(bytes("UNAPPROVED"));
        option.transfer(LIQUIDATOR, DUST);
        assertEq(option.balanceOf(LIQUIDATOR), 0, "liquidator holds no option");
        assertEq(option.balanceOf(address(this)), DUST, "dust stayed with sender");

        auction.executeBid(LIQUIDATOR);
        assertEq(auction.uncovered(), 0, "shortfall covered");
        assertEq(cash.balanceOf(INSURANCE), N, "insurance received 1000");
        assertEq(cash.balanceOf(address(auction)), 0, "auction emptied");
        assertEq(cash.balanceOf(address(this)), 0, "borrower received nothing yet");

        vm.expectRevert(bytes("covered"));
        auction.settle(address(this));
        assertEq(cash.balanceOf(address(this)), 0, "borrower still received nothing");
        assertEq(cash.balanceOf(INSURANCE), N, "insurance keeps 1000");

        address recipient = address(0x4444);
        vm.prank(recipient);
        option.approve(address(this), DUST);
        assertTrue(option.transfer(recipient, DUST));
        assertEq(option.balanceOf(recipient), DUST, "approved transfer landed");
        assertEq(option.balanceOf(address(this)), 0, "sender spent the dust");
        console2.log("insurance");
        console2.log(cash.balanceOf(INSURANCE));
        console2.log("borrower");
        console2.log(cash.balanceOf(address(this)));
    }
}
