// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CLOBLib._executeBuyOrder
// gives post-only BACKSTOP bids a one-tick buffer (a backstop bid crosses only when it
// is priced ABOVE the best ask), the mitigation recommended for C4 GTE Perps H-02.
// Standard-book bids keep the non-strict check. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r.sol";

// Patch verification for finding 64835 (GTE Perps H-02, backstop bid side frozen by
// the tick-size constraint). The control (the attack succeeds on the original code)
// is the PoC's own test,
// test/64835-h-02-backstop-bid-side-frozen-by-tick-size-constraint-code4r_exp.sol.
//
// Run offline: forge test --offline -vv
contract BackstopBidFrozenPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant TICK = 1e15;
    uint256 internal constant BID_AMOUNT = 5_000 ether;

    function _order(uint256 price, Side side) internal pure returns (Order memory) {
        return Order({price: price, amount: BID_AMOUNT, side: side, tif: TiF.MOC});
    }

    /// Same attack, patched book: the min-tick backstop bid now posts next to the
    /// attacker's min-tick ask, so the run's "bid should be frozen" check reverts and
    /// no frozen liquidity is marked. Replaying the attacker's step by hand shows the
    /// bid side stays open.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BackstopMarket book = e.vulnBook();
        MiniToken marker = e.marker();

        vm.expectRevert(bytes("min-tick backstop bid should be frozen"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no frozen-bid liquidity marked");
        assertEq(e.frozenBidAmount(), 0, "nothing recorded as frozen");

        // The attacker's step: park a SELL backstop at the smallest grid point.
        book.placeOrder(_order(TICK, Side.SELL), BookType.BACKSTOP);
        assertEq(book.getBestAsk(), TICK, "attacker ask parked at min tick");

        // The honest backstop bid at the same (minimum legal) price now posts.
        book.placeOrder(_order(TICK, Side.BUY), BookType.BACKSTOP);
        assertEq(book.numBids(), 1, "backstop bid posted");
        assertEq(book.getBestBid(), TICK, "best bid at min tick");
    }

    /// The post-only rule still works: a backstop bid priced ABOVE the best ask
    /// (one or more ticks through it) still reverts, a bid at the ask or below posts,
    /// off-grid and zero prices are still rejected.
    function test_patched_postOnlyStillRejectsCrossingBackstopBids() public {
        BackstopMarket book = new BackstopMarket(TICK);
        book.placeOrder(_order(2 * TICK, Side.SELL), BookType.BACKSTOP);
        assertEq(book.getBestAsk(), 2 * TICK, "best ask at 2 ticks");

        vm.expectRevert(PostOnlyOrderWouldBeFilled.selector);
        book.placeOrder(_order(3 * TICK, Side.BUY), BookType.BACKSTOP);

        book.placeOrder(_order(2 * TICK, Side.BUY), BookType.BACKSTOP);
        book.placeOrder(_order(TICK, Side.BUY), BookType.BACKSTOP);
        assertEq(book.numBids(), 2, "bids at and below the ask post");
        assertEq(book.getBestBid(), 2 * TICK, "best bid at the ask price");

        vm.expectRevert(OrderPriceOutOfBounds.selector);
        book.placeOrder(_order(TICK + 1, Side.BUY), BookType.BACKSTOP);
        vm.expectRevert(InvalidMakerPrice.selector);
        book.placeOrder(_order(0, Side.BUY), BookType.BACKSTOP);
        vm.expectRevert(InvalidBackstopOrder.selector);
        book.placeOrder(Order({price: TICK, amount: BID_AMOUNT, side: Side.BUY, tif: TiF.GTC}), BookType.BACKSTOP);
        assertEq(book.numBids(), 2, "rejected orders did not post");
    }

    /// The buffer is scoped to the backstop book: a post-only STANDARD bid priced at
    /// the best ask would be filled, so it still reverts as before; below the ask it posts.
    function test_patched_standardBookKeepsStrictPostOnly() public {
        BackstopMarket book = new BackstopMarket(TICK);
        book.placeOrder(_order(2 * TICK, Side.SELL), BookType.STANDARD);

        vm.expectRevert(PostOnlyOrderWouldBeFilled.selector);
        book.placeOrder(_order(2 * TICK, Side.BUY), BookType.STANDARD);

        book.placeOrder(_order(TICK, Side.BUY), BookType.STANDARD);
        assertEq(book.numBids(), 1, "standard bid below the ask posts");
        assertEq(book.getBestBid(), TICK, "best bid");
    }
}
