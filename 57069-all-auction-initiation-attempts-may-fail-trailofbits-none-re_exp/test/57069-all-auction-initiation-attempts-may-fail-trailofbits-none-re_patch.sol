// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GnosisTrade.init still approves
// the full sellAmount but auctions sellAmount * FEE_DENOMINATOR / (FEE_DENOMINATOR + feeNumerator),
// so EasyAuction's fee-inclusive pull fits in the allowance. This is how Reserve's GnosisTrade
// sizes the auction since release 1.0.0. Everything else, including the Exploit, is byte-for-byte
// the vulnerable file.
import "../patch/src/test/57069-all-auction-initiation-attempts-may-fail-trailofbits-none-re.sol";

// Patch verification for finding 57069 (all auction initiation attempts may fail).
// The control (the auction reverts on the original code) is the PoC's own test,
// test/57069-all-auction-initiation-attempts-may-fail-trailofbits-none-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57069PatchTest is Test {
    /// Same run, patched trade: the auction starts, so the PoC's own check that it did not
    /// (`require(trade.started() == false, "auction started")`) reverts the whole run.
    /// Then the same init outside the PoC's assertions: the collateral really is auctioned.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("auction started"));
        e.run();

        // The same funding and the same init(10100) call, without the PoC's bug assertions.
        Token sell = e.sell();
        GnosisTrade trade = e.trade();
        EasyAuction auction = e.auction();
        sell.mint(address(trade), 10100);
        trade.init(10100);

        assertTrue(trade.started(), "auction started");
        assertEq(trade.auctionId(), 1, "auction id 1");
        assertEq(auction.pulled(), 10100, "pull = 10000 * 101 / 100 = the 10100 allowance");
        assertEq(sell.balanceOf(address(trade)), 0, "no collateral stuck in the trade");
        assertEq(sell.balanceOf(address(auction)), 10100, "auction holds all 10100");
    }

    /// Honest flow: once the auction is open a bidder can pay, as in the PoC's control.
    function test_patched_auctionStartsAndBidderPays() public {
        Token sell = new Token();
        Token buy = new Token();
        EasyAuction auction = new EasyAuction();
        GnosisTrade trade = new GnosisTrade(sell, auction);
        sell.mint(address(trade), 10100);
        trade.init(10100);

        assertTrue(trade.started(), "auction started");
        assertEq(trade.auctionId(), 1, "auction id 1");
        assertEq(sell.balanceOf(address(trade)), 0, "collateral left the trade");
        assertEq(sell.balanceOf(address(auction)), 10100, "auction holds the collateral");
        assertEq(sell.allowance(address(trade), address(auction)), 0, "allowance fully used");

        buy.mint(address(this), 5000);
        buy.approve(address(auction), 5000);
        auction.bid(buy, 5000);
        assertEq(auction.bids(), 5000, "bidder paid 5000");
        assertEq(buy.balanceOf(address(auction)), 5000, "auction received the bid");
    }

    /// A budget that does not divide evenly: the floor keeps the fee-inclusive pull within the
    /// allowance (20000 -> auction 19801, pull 19999), so the auction still starts.
    function test_patched_roundingStaysWithinAllowance() public {
        Token sell = new Token();
        EasyAuction auction = new EasyAuction();
        GnosisTrade trade = new GnosisTrade(sell, auction);
        sell.mint(address(trade), 20000);
        trade.init(20000);

        assertTrue(trade.started(), "auction started");
        assertEq(auction.pulled(), 19999, "pull fits in the 20000 allowance");
        assertEq(sell.balanceOf(address(trade)), 1, "1 unit of rounding dust stays");
    }
}
