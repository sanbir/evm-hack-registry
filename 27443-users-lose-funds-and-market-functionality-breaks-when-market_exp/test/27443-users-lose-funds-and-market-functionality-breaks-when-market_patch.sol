// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancelOrderFarFromOracle
// credits the order owner's escrow before unlinking, and reverts if the order is
// not active, as LibOrders.cancelBid does. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/27443-users-lose-funds-and-market-functionality-breaks-when-market.sol";

// Patch verification for finding 27443 (far-from-oracle cancel skips the escrow refund).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27443-users-lose-funds-and-market-functionality-breaks-when-market_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoCancelFarFromOraclePatchTest is Test {
    /// Same attack, patched book: the cancel refunds Bob, so run()'s check that his
    /// escrow stayed at 0 reverts and the 1000 units are not left locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        OrderBook ob = e.ob();
        Actor bob = e.bob();

        vm.expectRevert(bytes("bob was refunded - bug not triggered"));
        e.run();

        assertEq(token.balanceOf(address(ob)), 0, "order book holds nothing after the reverted run");
        assertEq(ob.escrowed(address(bob)), 0, "no escrow booked");
        assertEq(token.balanceOf(address(bob)), 0, "bob holds nothing");
        assertEq(e.bobEscrowedAfterCancel(), 0, "harm flag never stored");
        assertEq(e.obLockedBalance(), 0, "locked-balance flag never stored");
        console2.log("reverted run; order book balance", token.balanceOf(address(ob)));
    }

    /// An honest book still works: the 65000 gate and the last-order check hold, a
    /// far-from-oracle cancel refunds the owner (who can withdraw), a second cancel
    /// does not mint escrow, and the owner-only cancelBid path still refunds.
    function test_patched_farFromOracleCancelRefundsOwner() public {
        MockToken token = new MockToken();
        OrderBook ob = new OrderBook(token);
        Actor bob = new Actor(token, ob);
        Actor alice = new Actor(token, ob);

        bob.deposit(1000);
        uint16 bobId = bob.createBid(1000);
        assertEq(ob.escrowed(address(bob)), 0, "bob locked into the bid");
        assertEq(token.balanceOf(address(ob)), 1000, "book holds bob's deposit");

        vm.expectRevert(bytes("order id too low"));
        ob.cancelOrderFarFromOracle(bobId, 1);
        assertEq(ob.escrowed(address(bob)), 0, "below 65000 the bid stays locked");

        ob.__test_setOrderId(65000);
        vm.expectRevert(bytes("cannot cancel more than 1000 orders"));
        ob.cancelOrderFarFromOracle(bobId, 1001);
        assertEq(ob.escrowed(address(bob)), 0, "over-limit cancel does not touch escrow");

        alice.deposit(50);
        uint16 aliceId = alice.createBid(50);
        vm.expectRevert(bytes("not last order"));
        ob.cancelOrderFarFromOracle(bobId, 1);
        assertEq(ob.escrowed(address(bob)), 0, "a non-tail order is not refunded or unlinked");

        address anyone = address(0xBEEF);
        vm.prank(anyone);
        ob.cancelOrderFarFromOracle(aliceId, 1);
        assertEq(ob.escrowed(address(alice)), 50, "alice refunded by a non-owner");
        alice.withdraw(50);
        assertEq(token.balanceOf(address(alice)), 50, "alice withdrew");

        vm.prank(anyone);
        ob.cancelOrderFarFromOracle(bobId, 1);
        assertEq(ob.escrowed(address(bob)), 1000, "bob refunded");
        (address owner, uint256 amount,,, OrderBook.O status) = ob.bids(bobId);
        assertEq(owner, address(bob), "order still records bob");
        assertEq(amount, 1000, "order amount unchanged");
        assertEq(uint256(status), uint256(OrderBook.O.Cancelled), "order cancelled");

        bob.withdraw(1000);
        assertEq(token.balanceOf(address(bob)), 1000, "bob withdrew the refund");
        assertEq(token.balanceOf(address(ob)), 0, "book empty");
        assertEq(ob.escrowed(address(bob)), 0, "escrow spent by withdraw");

        vm.expectRevert(bytes("not active"));
        ob.cancelOrderFarFromOracle(bobId, 1);
        assertEq(ob.escrowed(address(bob)), 0, "second cancel did not mint escrow");

        bob.deposit(400);
        uint16 id2 = bob.createBid(400);
        vm.prank(address(bob));
        ob.cancelBid(id2);
        assertEq(ob.escrowed(address(bob)), 400, "cancelBid still refunds the owner");
        bob.withdraw(400);
        assertEq(token.balanceOf(address(bob)), 1400, "both refunds withdrawn");
        console2.log("bob token balance", token.balanceOf(address(bob)));
    }
}
