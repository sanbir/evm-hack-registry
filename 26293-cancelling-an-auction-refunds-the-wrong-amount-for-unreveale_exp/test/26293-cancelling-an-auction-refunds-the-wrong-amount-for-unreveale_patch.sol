// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CancelAuction26293.cancel
// pays unrevealedAmount[i], the change Term shipped for the unrevealed-offer refund.
// Everything else is the vulnerable file, including CancelAuctionFixed26293 and Exploit.
import "../patch/src/test/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale.sol";

// Patch verification for finding 26293 (cancel refunds sortedOffers[i].amount).
// The control (the short refund on the original code) is the PoC's own test,
// test/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26293PatchTest is Test {
    uint256 internal constant LOCKED = 5000 ether;
    uint256 internal constant REVEALED = 100 ether;

    /// Same run, patched cancel: the offeror is refunded 5000, so the exploit's
    /// check that only 100 came back reverts and the 4900 is not left behind.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("refunded"));
        e.run();

        // The run was rolled back. The auction is created inside run(), so nothing
        // was recorded and no purchase tokens remain outside it.
        assertEq(e.parked(), 0, "parked");
        assertEq(e.refunded(), 0, "refunded");
        assertEq(e.stuck(), 0, "stuck");
        assertEq(e.offerorGot(), 0, "offeror");
        assertEq(address(e.cash()), address(0), "cash");
        assertEq(address(e.auction()), address(0), "auction");

        // The same inputs run() records, without its require(refunded == 100).
        Cash26293 cash = new Cash26293();
        CancelAuction26293 auction = new CancelAuction26293(cash);
        address offeror = address(0xBEEF);
        cash.mint(address(auction), LOCKED);
        auction.record(offeror, LOCKED, REVEALED);
        uint256 refunded = auction.cancel();
        assertEq(refunded, LOCKED, "full refund");
        assertEq(auction.lastRefund(), LOCKED, "lastRefund");
        assertEq(cash.balanceOf(offeror), LOCKED, "offeror paid 5000");
        assertEq(cash.balanceOf(address(auction)), 0, "nothing stuck");
        console2.log("patched refund");
        console2.log(refunded);
        console2.log("left in auction");
        console2.log(cash.balanceOf(address(auction)));
    }

    /// An honest cancel returns the unrevealed offer's amount. When that amount
    /// matches the revealed offer, the auction is emptied. When it does not, the
    /// offeror still receives their own amount and not sortedAmount.
    function test_patched_cancelRefundsUnrevealedAmount() public {
        address offeror = address(0xA11CE);

        Cash26293 cash = new Cash26293();
        CancelAuction26293 auction = new CancelAuction26293(cash);
        cash.mint(address(auction), LOCKED);
        auction.record(offeror, LOCKED, LOCKED);
        assertEq(auction.cancel(), LOCKED, "matching amounts");
        assertEq(cash.balanceOf(offeror), LOCKED, "offeror");
        assertEq(cash.balanceOf(address(auction)), 0, "empty");
        assertEq(auction.lastRefund(), LOCKED, "lastRefund");

        Cash26293 cash2 = new Cash26293();
        CancelAuction26293 auction2 = new CancelAuction26293(cash2);
        cash2.mint(address(auction2), LOCKED);
        auction2.record(offeror, 2500 ether, REVEALED);
        assertEq(auction2.cancel(), 2500 ether, "unrevealed amount");
        assertEq(cash2.balanceOf(offeror), 2500 ether, "not the revealed 100");
        assertEq(cash2.balanceOf(address(auction2)), 2500 ether, "remainder stays");
        assertEq(auction2.lastRefund(), 2500 ether, "lastRefund is unrevealed");
        console2.log("honest matching refund");
        console2.log(LOCKED);
        console2.log("honest partial refund");
        console2.log(uint256(2500 ether));
    }
}
