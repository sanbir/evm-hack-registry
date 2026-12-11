// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the 6-arg SimpleMarket-style
// offer() now inserts the new offer into the sorted book, the way Rubicon's fixed
// RubiconMarket routes that overload through its sorted offer path (_matcho -> _sort), and
// cancel() unlinks sorted offers with _unsort. Everything else, including the Exploit and
// the Maker it drives, is byte-for-byte the vulnerable file.
import "../patch/src/test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon.sol";

// Patch verification for finding 48949 (Rubicon H-10, some offers can't be cancelled).
// The control (cancel reverts with "can't hide" on the original code) is the PoC's own test,
// test/48949-h-10-some-offers-cant-be-cancelled-code4rena-rubicon-rubicon_exp.sol.
//
// Run offline: forge test --offline -vv
contract OffersCantBeCancelledPatchTest is Test {
    /// Same run, patched market: the maker's cancel succeeds, so the run's own
    /// `require(!cancelled, "cancel should fail")` reverts. Replaying the same steps
    /// shows the maker gets the 90 PAY back and nothing stays in the market.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 pay = e.payToken();
        RubiconMarket market = e.market();
        Maker maker = e.maker();
        uint256 locked = e.LOCKED();

        vm.expectRevert(bytes("cancel should fail"));
        e.run();

        // The run is rolled back: nothing is locked in the market.
        assertEq(pay.balanceOf(address(market)), 0, "market holds nothing");
        assertEq(pay.balanceOf(address(maker)), locked, "maker keeps 90 PAY");

        // The same steps, without the run's assertion that cancel fails.
        uint256 id = maker.placeOffer(locked, address(e.buyToken()), 100e18);
        assertEq(pay.balanceOf(address(market)), locked, "offer escrows 90 PAY");
        assertTrue(market.isOfferSorted(id), "6-arg offer is now in the sorted book");
        assertEq(market._best(address(pay), address(e.buyToken())), id, "offer is the best of its pair");

        assertTrue(maker.tryCancel(id), "cancel succeeds");
        assertEq(pay.balanceOf(address(maker)), locked, "maker refunded 90 PAY");
        assertEq(pay.balanceOf(address(market)), 0, "nothing locked in the market");
        assertEq(market.getOfferPayAmt(id), 0, "offer deleted");
        assertEq(market._best(address(pay), address(e.buyToken())), 0, "book empty again");

        // Direct cancel by the owner no longer reverts with "can't hide".
        pay.mint(address(maker), 1e18);
        uint256 id2 = maker.placeOffer(1e18, address(e.buyToken()), 1e18);
        vm.prank(address(maker));
        assertTrue(market.cancel(id2), "direct cancel works");
        assertEq(pay.balanceOf(address(maker)), locked + 1e18, "second offer refunded");
    }

    /// The market still works as an order book: several offers on one pair are kept in
    /// price order, and any of them (best, middle, worst) can be cancelled and refunded
    /// with the links of the others intact.
    function test_patched_sortedBookCancelAnyOffer() public {
        MockERC20 pay = new MockERC20("Pay", "PAY");
        MockERC20 buy = new MockERC20("Buy", "BUY");
        RubiconMarket market = new RubiconMarket();
        Maker a = new Maker(market, pay);
        Maker b = new Maker(market, pay);
        Maker c = new Maker(market, pay);
        pay.mint(address(a), 10e18);
        pay.mint(address(b), 10e18);
        pay.mint(address(c), 10e18);

        // Asks of 10 PAY for 20 / 10 / 15 BUY: b's (cheapest for a taker) is the best.
        uint256 ia = a.placeOffer(10e18, address(buy), 20e18);
        uint256 ib = b.placeOffer(10e18, address(buy), 10e18);
        uint256 ic = c.placeOffer(10e18, address(buy), 15e18);
        assertEq(pay.balanceOf(address(market)), 30e18, "three offers escrowed");

        // Book: best = ib, then ic, then ia (worst).
        assertEq(market._best(address(pay), address(buy)), ib, "best");
        assertEq(market._prev(ib), ic, "below best");
        assertEq(market._prev(ic), ia, "worst");
        assertEq(market._rank(ia), ic, "worst -> higher");
        assertEq(market._rank(ic), ib, "middle -> best");
        assertTrue(market.isOfferSorted(ia) && market.isOfferSorted(ib) && market.isOfferSorted(ic));

        // Cancel the middle offer: ia and ib are relinked.
        assertTrue(c.tryCancel(ic), "cancel middle");
        assertEq(pay.balanceOf(address(c)), 10e18, "c refunded");
        assertEq(market._prev(ib), ia, "relinked down");
        assertEq(market._rank(ia), ib, "relinked up");

        // Cancel the best offer: ia becomes the best.
        assertTrue(b.tryCancel(ib), "cancel best");
        assertEq(pay.balanceOf(address(b)), 10e18, "b refunded");
        assertEq(market._best(address(pay), address(buy)), ia, "new best");
        assertEq(market._rank(ia), 0, "best has no higher offer");

        // Cancel the last offer: the pair's book is empty and the market holds nothing.
        assertTrue(a.tryCancel(ia), "cancel last");
        assertEq(pay.balanceOf(address(a)), 10e18, "a refunded");
        assertEq(market._best(address(pay), address(buy)), 0, "book empty");
        assertEq(pay.balanceOf(address(market)), 0, "nothing left in escrow");

        // Only the owner can cancel.
        pay.mint(address(a), 1e18);
        uint256 id = a.placeOffer(1e18, address(buy), 1e18);
        vm.expectRevert(bytes("not owner"));
        market.cancel(id);
    }
}
