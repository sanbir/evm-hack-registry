// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.cancelOrder removes the
// requested order id from the price list instead of popping the tail, the fix Talentir shipped
// in commit 29e5bc9a (`orderList[price].pop(false)` -> `orderList[price].remove(_orderId)`).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import {
    Exploit,
    Market,
    Token
} from "../patch/src/test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde.sol";

// Patch verification for finding 60731 (_removeOrder pops the tail instead of the order id).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_exp.sol.
//
// Run offline: cd 60731-incorrect-accounting-in-removeorder-leading-to-loss-of-orde_exp && forge test --offline -vv
contract Finding60731PatchTest is Test {
    /// Same attack, patched Market: canceling B leaves A on the book, so the run's
    /// `require(!onBookA, "A stayed on the book")` fails and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Market market = e.market();

        vm.expectRevert(bytes("A stayed on the book"));
        e.run();

        // The whole run is rolled back: no escrow is stranded in the market.
        assertEq(token.balanceOf(address(market)), 0, "no escrow locked in the market");
        assertEq(token.balanceOf(address(e)), 140 ether, "maker keeps all 140 TOKEN");
    }

    /// The same two-order sequence by an honest maker: canceling B removes B only,
    /// A stays on the book as the best (oldest) order, and canceling A returns its 100 TOKEN.
    function test_patched_cancelRemovesOnlyTheRequestedOrder() public {
        Token token = new Token("Talent", "TLNT", 18);
        Market market = new Market(token);
        token.mint(address(this), 140 ether);
        token.approve(address(market), 140 ether);

        uint256 idA = market.addOrder(1, 100 ether);
        uint256 idB = market.addOrder(1, 40 ether);
        assertEq(market.getBestOrder(1), idA, "oldest order is best");

        market.cancelOrder(idB);
        (,,, bool activeA, bool onBookA) = market.orders(idA);
        assertTrue(activeA && onBookA, "A left the book");
        assertEq(market.getBestOrder(1), idA, "A is still the best order");
        assertEq(token.balanceOf(address(market)), 100 ether, "only A's escrow remains");
        assertEq(token.balanceOf(address(this)), 40 ether, "B refunded");

        market.cancelOrder(idA);
        assertEq(token.balanceOf(address(market)), 0, "A escrow returned");
        assertEq(token.balanceOf(address(this)), 140 ether, "maker got both refunds");
        vm.expectRevert(bytes("empty"));
        market.getBestOrder(1);
    }

    /// Removing from the middle keeps the remaining orders in time priority (FIFO).
    function test_patched_middleRemovalKeepsTimePriority() public {
        Token token = new Token("Talent", "TLNT", 18);
        Market market = new Market(token);
        token.mint(address(this), 30 ether);
        token.approve(address(market), 30 ether);

        uint256 id1 = market.addOrder(7, 10 ether);
        uint256 id2 = market.addOrder(7, 10 ether);
        uint256 id3 = market.addOrder(7, 10 ether);

        market.cancelOrder(id2);
        assertEq(market.getBestOrder(7), id1, "oldest order still first");
        market.cancelOrder(id1);
        assertEq(market.getBestOrder(7), id3, "next oldest order is next");
        (,,, bool active3, bool onBook3) = market.orders(id3);
        assertTrue(active3 && onBook3, "order 3 untouched");
        assertEq(token.balanceOf(address(market)), 10 ether, "only order 3's escrow remains");
    }
}
