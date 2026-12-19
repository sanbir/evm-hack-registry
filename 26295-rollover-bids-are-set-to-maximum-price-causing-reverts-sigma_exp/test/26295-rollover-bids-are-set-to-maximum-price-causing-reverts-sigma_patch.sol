// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TermAuction no longer
// replaces a rollover bid's submitted price with type(uint256).max. Everything else
// is the vulnerable file, including Exploit.run and TermAuctionFixed.
import "../patch/src/test/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma.sol";

// Patch verification for finding 26295 (rollover bids priced at uint256 max).
// The control (the max price makes clearing revert, and the submitted price of 120
// clears at 110) is the PoC's own test,
// test/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26295PatchTest is Test {
    /// Same run, patched auction: the filled price stays 120, so the exploit's check
    /// that it was replaced with uint256 max reverts and the mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("price is max"));
        e.run();

        assertEq(e.purchase().totalSupply(), 0, "mint rolled back");
        assertEq(e.purchase().balanceOf(address(e.auction())), 0, "nothing stuck");
        assertEq(e.purchase().balanceOf(e.bidder()), 0, "bidder still unpaid by the attack");
        assertEq(e.auction().clearingPrice(), 0, "no clearing price");
        assertFalse(e.auction().cleared(), "not cleared");

        Bid memory filled = e.auction()._fillRevealedBidsForAuctionClearing(
            Bid({isRollover: true, bidPriceRevealed: 120})
        );
        assertEq(filled.bidPriceRevealed, 120, "rollover price kept");
        console2.log("patched filled rollover price");
        console2.log(filled.bidPriceRevealed);
        console2.log("auction balance after reverted run");
        console2.log(e.purchase().balanceOf(address(e.auction())));
    }

    /// An honest rollover at 120 against an offer of 100 clears at 110 and pays the
    /// 1000 purchase tokens. A non-rollover bid keeps its price too.
    function test_patched_rolloverClearsAtSubmittedPrice() public {
        MockToken purchase = new MockToken();
        Receiver bidder = new Receiver();
        TermAuction auction = new TermAuction(address(purchase), address(bidder));
        purchase.mint(address(auction), 1_000 ether);

        Bid memory filled = auction._fillRevealedBidsForAuctionClearing(
            Bid({isRollover: true, bidPriceRevealed: 120})
        );
        assertEq(filled.bidPriceRevealed, 120, "submitted price kept");

        auction.clear(100, filled.bidPriceRevealed);

        assertEq(auction.clearingPrice(), 110, "mid price");
        assertEq(purchase.balanceOf(address(bidder)), 1_000 ether, "1000 paid");
        assertEq(purchase.balanceOf(address(auction)), 0, "auction empty");
        assertTrue(auction.cleared(), "cleared");

        Bid memory plain = auction._fillRevealedBidsForAuctionClearing(
            Bid({isRollover: false, bidPriceRevealed: 80})
        );
        assertEq(plain.bidPriceRevealed, 80, "plain bid kept");

        vm.expectRevert(bytes("rollover price"));
        auction._fillRevealedBidsForAuctionClearing(
            Bid({isRollover: true, bidPriceRevealed: type(uint256).max})
        );

        console2.log("clearing price");
        console2.log(auction.clearingPrice());
        console2.log("bidder balance");
        console2.log(purchase.balanceOf(address(bidder)));
    }
}
