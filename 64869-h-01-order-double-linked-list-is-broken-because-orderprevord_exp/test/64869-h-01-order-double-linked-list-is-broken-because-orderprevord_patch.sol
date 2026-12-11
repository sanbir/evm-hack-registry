// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BookLib._updateLimitPostOrder
// writes the new order's back-pointer to the stored order (`self.orders[order.id]`)
// instead of the memory copy it was handed. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    BookVuln,
    MiniToken
} from "../patch/src/test/64869-h-01-order-double-linked-list-is-broken-because-orderprevord.sol";

// Patch verification for finding 64869 (GTE CLOB H-01: order.prevOrderId not persisted).
// The control (the list is corrupted on the original code) is the PoC's own test,
// test/64869-h-01-order-double-linked-list-is-broken-because-orderprevord_exp.sol.
//
// Run (local, no fork): forge test --offline -vv
contract OrderPrevIdPatchTest is Test {
    uint256 internal constant PRICE = 1000;
    uint256 internal constant AMOUNT = 100;
    address internal constant MAKER = 0x000000000000000000000000000000000000bEEF;

    /// Same attack, patched book: order2's back-pointer is now stored, so the Exploit's
    /// own assertion that the back-pointer is null fails and run() reverts; nothing is
    /// orphaned. The same calls against a patched BookVuln leave the list consistent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("A: buggy back-pointer must be null"));
        e.run();

        // The whole run rolled back: no orphaned-order marker was minted.
        assertEq(e.sinkMarkerBalance(), 0, "no orphaned order recorded");
        assertEq(e.markerAddr(), address(0), "marker never deployed");

        // Replay the attack's calls on the patched book directly and check the harm.
        BookVuln bv = new BookVuln();
        bv.addSell(1, PRICE, AMOUNT, MAKER);
        bv.addSell(2, PRICE, AMOUNT, MAKER);
        assertEq(bv.getPrevOrderId(2), 1, "order2.prevOrderId persisted to order1");
        assertEq(bv.getNextOrderId(1), 2, "order1.nextOrderId still order2");

        bv.removeSell(2);
        assertEq(bv.getAskHead(PRICE), 1, "limit.headOrder stays order1");
        assertEq(bv.getAskTail(PRICE), 1, "limit.tailOrder falls back to order1 (not null)");
        assertEq(uint256(bv.getAskNumOrders(PRICE)), 1, "one order left");
        assertTrue(bv.orderExists(1), "order1 live and reachable");
        assertEq(bv.getNextOrderId(1), 0, "order1 is the tail again");
    }

    /// The book still works as a doubly-linked list: three orders link both ways,
    /// removing the middle, tail and head keeps head/tail correct, and the limit
    /// accepts new orders afterwards.
    function test_patched_linkedListAddRemoveWorks() public {
        BookVuln bv = new BookVuln();
        bv.addSell(1, PRICE, AMOUNT, MAKER);
        bv.addSell(2, PRICE, AMOUNT, MAKER);
        bv.addSell(3, PRICE, AMOUNT, MAKER);

        assertEq(bv.getPrevOrderId(1), 0, "head has no prev");
        assertEq(bv.getPrevOrderId(2), 1, "2 <- 1");
        assertEq(bv.getPrevOrderId(3), 2, "3 <- 2");
        assertEq(bv.getNextOrderId(1), 2, "1 -> 2");
        assertEq(bv.getNextOrderId(2), 3, "2 -> 3");
        assertEq(bv.getAskHead(PRICE), 1, "head");
        assertEq(bv.getAskTail(PRICE), 3, "tail");
        assertEq(uint256(bv.getAskNumOrders(PRICE)), 3, "3 orders");

        // Remove the middle order: 1 <-> 3.
        bv.removeSell(2);
        assertEq(bv.getNextOrderId(1), 3, "1 -> 3");
        assertEq(bv.getPrevOrderId(3), 1, "3 <- 1");
        assertEq(bv.getAskHead(PRICE), 1, "head after middle removal");
        assertEq(bv.getAskTail(PRICE), 3, "tail after middle removal");

        // Remove the tail: only 1 left.
        bv.removeSell(3);
        assertEq(bv.getAskHead(PRICE), 1, "head after tail removal");
        assertEq(bv.getAskTail(PRICE), 1, "tail after tail removal");
        assertEq(bv.getNextOrderId(1), 0, "1 is the tail");

        // New orders append behind order1.
        bv.addSell(4, PRICE, AMOUNT, MAKER);
        assertEq(bv.getNextOrderId(1), 4, "1 -> 4");
        assertEq(bv.getPrevOrderId(4), 1, "4 <- 1");
        assertEq(bv.getAskTail(PRICE), 4, "tail is 4");

        // Remove the head: 4 becomes head and tail.
        bv.removeSell(1);
        assertEq(bv.getAskHead(PRICE), 4, "head after head removal");
        assertEq(bv.getAskTail(PRICE), 4, "tail after head removal");
        assertEq(bv.getPrevOrderId(4), 0, "4 has no prev");
        assertEq(uint256(bv.getAskNumOrders(PRICE)), 1, "one order left");
    }
}
