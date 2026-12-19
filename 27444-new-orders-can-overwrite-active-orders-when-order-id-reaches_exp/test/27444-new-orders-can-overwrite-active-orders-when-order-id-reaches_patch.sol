// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancelOrderFarFromOracle
// reverts unless the order is still Active, the NotActiveOrder check DittoETH's
// cancelBid/cancelAsk make before unlinking. Everything else is the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/27444-new-orders-can-overwrite-active-orders-when-order-id-reaches.sol";

// Patch verification for finding 27444 (reuse-chain self-loop once orderId reaches 65000).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27444-new-orders-can-overwrite-active-orders-when-order-id-reaches_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoOrderIdReuseSelfLoopPatchTest is Test {
    /// Same attack, patched book: the second cancel of Eve's already-cancelled id
    /// reverts, so Bob's 500 is never stranded and the two later orders do not share an id.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        OrderBook ob = e.ob();
        assertEq(token.balanceOf(address(ob)), 0, "setup: book holds nothing");

        vm.expectRevert(bytes("not active"));
        e.run();

        // run() rolled back. The book never received Bob's 500, and no order ids were recorded.
        assertEq(token.balanceOf(address(ob)), 0, "book still holds nothing");
        assertEq(e.bobOrderId(), 0, "bob id not recorded");
        assertEq(e.carolOrderId(), 0, "carol id not recorded");
        assertEq(ob.escrowed(address(e.bob())), 0, "bob escrow untouched");

        // Same prefix on the still-empty book: the rejected re-cancel leaves the free list
        // usable, so Bob and Carol receive distinct ids and Bob can recover his 500.
        Actor eve = e.eve();
        Actor bob = e.bob();
        Actor carol = e.carol();
        uint16 eveId = eve.createOrder(0);
        eve.cancelOwn(eveId);
        ob.__test_setOrderId(65000);
        vm.expectRevert(bytes("not active"));
        eve.cancelOrderFarFromOracle(eveId);

        bob.deposit(500);
        uint16 bobId = bob.createOrder(500);
        uint16 carolId = carol.createOrder(0);
        assertTrue(carolId != bobId, "carol collided with bob");
        (address bobOwner, uint256 bobAmt,,,) = ob.orders(bobId);
        assertEq(bobOwner, address(bob), "bob's order overwritten");
        assertEq(bobAmt, 500, "bob's amount lost");
        bob.cancelOwn(bobId);
        assertEq(ob.escrowed(address(bob)), 500, "bob could not recover 500");
    }

    /// An honest last order can still be cancelled by anyone once orderId >= 65000,
    /// and the freed id is handed out once. A non-last order is still rejected.
    function test_patched_lastActiveOrderCancelsAndIdsStayDistinct() public {
        MockToken token = new MockToken();
        OrderBook ob = new OrderBook(token);
        Actor eve = new Actor(token, ob);
        Actor bob = new Actor(token, ob);
        Actor carol = new Actor(token, ob);

        eve.deposit(10);
        uint16 firstId = eve.createOrder(4);
        uint16 lastId = eve.createOrder(6);
        ob.__test_setOrderId(65000);

        vm.expectRevert(bytes("not last order"));
        bob.cancelOrderFarFromOracle(firstId);
        (address firstOwner,,,, OrderBook.O firstStatus) = ob.orders(firstId);
        assertEq(firstOwner, address(eve), "non-last order owner changed");
        assertTrue(firstStatus == OrderBook.O.Active, "non-last order was cancelled");

        bob.cancelOrderFarFromOracle(lastId);
        (,,,, OrderBook.O lastStatus) = ob.orders(lastId);
        assertTrue(lastStatus == OrderBook.O.Cancelled, "last active order not cancelled");

        bob.deposit(500);
        uint16 bobId = bob.createOrder(500);
        assertEq(bobId, lastId, "cancelled id was not reused");
        carol.deposit(777);
        uint16 carolId = carol.createOrder(777);
        assertTrue(carolId != bobId, "second new order reused bob's id");
        (address bobOwner, uint256 bobAmt,,,) = ob.orders(bobId);
        assertEq(bobOwner, address(bob), "bob's order missing");
        assertEq(bobAmt, 500, "bob's amount missing");
        (address carolOwner, uint256 carolAmt,,,) = ob.orders(carolId);
        assertEq(carolOwner, address(carol), "carol's order missing");
        assertEq(carolAmt, 777, "carol's amount missing");

        bob.cancelOwn(bobId);
        assertEq(ob.escrowed(address(bob)), 500, "owner cancel did not return 500");
    }
}
