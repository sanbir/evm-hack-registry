// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched Market: closeMarket freezes the current batch (Wildcat b25e528,
// pendingWithdrawalExpiry = 0). Later queues open a new batch that cannot be
// executed until the next timestamp. The control is the PoC's own test.
import "../patch/src/test/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last.sol";

contract Finding41701PatchTest is Test {
    /// Same run, patched market. Bob's post-close execute hits a still-pending
    /// batch and reverts, so the transaction rolls back: nothing is paid and
    /// Laurence is not left with a burned claim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash token = e.token();
        Market market = e.market();

        vm.expectRevert(bytes("not expired"));
        e.run();

        assertEq(e.aliceGot(), 0, "alice rolled back");
        assertEq(e.bobGot(), 0, "bob rolled back");
        assertFalse(e.laurenceReverted(), "flag rolled back");
        assertEq(token.balanceOf(e.LAURENCE()), 0, "laurence");
        assertEq(token.balanceOf(e.ALICE()), 0, "alice");
        assertEq(token.balanceOf(address(market)), 0, "market still empty");
        assertEq(market.scaledBalance(e.LAURENCE()), 0, "no leftover claim");
        assertEq(market.normalizedUnclaimedWithdrawals(), 0, "batch rolled back");
        console2.log("patched run reverted: not expired");
    }

    /// Everyone who queued before close is paid from that frozen batch.
    /// 100 + 1 + 1 scaled units at 3x is 306 ETH, split 300 / 3 / 3.
    function test_patched_fullBatchBeforeClosePaysEveryone() public {
        Exploit e = new Exploit();
        Market market = e.market();
        Cash token = e.token();
        market.deposit(e.ALICE(), 100 ether);
        market.deposit(e.BOB(), 1 ether);
        market.deposit(e.LAURENCE(), 1 ether);
        token.mint(address(market), 306 ether);

        market.queueFullWithdrawal(e.ALICE());
        market.queueFullWithdrawal(e.BOB());
        market.queueFullWithdrawal(e.LAURENCE());
        market.closeMarket();

        assertEq(market.executeWithdrawal(e.ALICE()), 300 ether, "alice");
        assertEq(market.executeWithdrawal(e.BOB()), 3 ether, "bob");
        assertEq(market.executeWithdrawal(e.LAURENCE()), 3 ether, "laurence");
        assertEq(token.balanceOf(e.LAURENCE()), 3 ether, "laurence paid");
        assertEq(token.balanceOf(address(market)), 0, "market empty");
        console2.log("frozen batch paid 300 + 3 + 3 ether");
    }

    /// The attack's ordering: Alice executes the batch she queued before close.
    /// Bob's 1-wei queues and Laurence's 3 ETH join a new batch. That batch
    /// cannot be executed in this timestamp. One second later both are paid
    /// from its own totals, and 1 wei of rounding dust is all that remains.
    function test_patched_laterQueueDoesNotShrinkEarlierBatch() public {
        Exploit e = new Exploit();
        Market market = e.market();
        Cash token = e.token();
        address alice = e.ALICE();
        address bob = e.BOB();
        address laurence = e.LAURENCE();
        market.deposit(alice, 100 ether);
        market.deposit(bob, 3);
        market.deposit(laurence, 1 ether);
        token.mint(address(market), 300 ether + 3 ether + 5);

        market.queueFullWithdrawal(alice);
        market.closeMarket();
        market.queueWithdrawal(bob, 1);
        market.queueWithdrawal(bob, 1);
        market.queueFullWithdrawal(bob);
        market.queueFullWithdrawal(laurence);

        assertEq(market.normalizedAmountPaid(), 300 ether, "batch 0 total unchanged");
        assertEq(market.scaledTotalAmount(), 100 ether, "batch 0 scaled unchanged");
        assertEq(market.executeWithdrawal(alice), 300 ether, "alice");

        vm.expectRevert(bytes("not expired"));
        market.executeWithdrawal(bob);
        vm.expectRevert(bytes("not expired"));
        market.executeWithdrawal(laurence);

        vm.warp(block.timestamp + 1);
        assertEq(market.executeWithdrawal(bob), 8, "bob");
        assertEq(market.executeWithdrawal(laurence), 3 ether - 4, "laurence");
        assertEq(token.balanceOf(laurence), 3 ether - 4, "laurence paid");
        assertEq(token.balanceOf(address(market)), 1, "dust");
        assertEq(market.scaledBalance(laurence), 0, "queued away");
        console2.log("laurence received");
        console2.log(token.balanceOf(laurence));
        console2.log("dust left");
        console2.log(token.balanceOf(address(market)));
    }
}
