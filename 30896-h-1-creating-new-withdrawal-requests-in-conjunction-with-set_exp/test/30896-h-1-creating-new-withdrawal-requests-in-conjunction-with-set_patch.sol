// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RioLRTWithdrawalQueue.
// queueCurrentEpochSettlement increments currentEpoch after storing the aggregate root,
// the fix Rio shipped (rio-org/rio-sherlock-audit pull 1). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/30896-h-1-creating-new-withdrawal-requests-in-conjunction-with-set.sol";

// Patch verification for finding 30896 (settled EigenLayer epoch is never advanced).
// The control (Bob's 10 stays in the queue on the original code) is the PoC's own test,
// test/30896-h-1-creating-new-withdrawal-requests-in-conjunction-with-set_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30896PatchTest is Test {
    /// Same run, patched queue: the epoch advances when the settlement is queued, so the
    /// exploit's check that it is still 0 fails and the run is rolled back. Replaying the
    /// same steps by hand shows Bob's withdrawal lands in epoch 1 and he is paid his 10.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        RioLRTWithdrawalQueue queue = e.queue();
        User alice = e.alice();
        User bob = e.bob();

        vm.expectRevert(bytes("epoch was incremented"));
        e.run();

        // Rolled back: nothing is in the queue, both users still hold their 10.
        assertEq(token.balanceOf(address(queue)), 0, "queue empty");
        assertEq(token.balanceOf(address(bob)), 10 ether, "bob untouched");
        assertEq(token.balanceOf(address(alice)), 10 ether, "alice untouched");

        // The same sequence, step by step, against the patched queue.
        alice.approveAndQueue(queue, token, 10 ether);
        queue.queueCurrentEpochSettlement(bytes32(uint256(1)));
        assertEq(queue.currentEpoch(address(token)), 1, "epoch advanced at queue time");
        queue.settleEpochFromEigenLayer(0);
        alice.claim(queue, 0);
        bob.approveAndQueue(queue, token, 10 ether);

        (, uint256 owed0, uint256 received0,) = queue.epochs(address(token), 0);
        assertEq(owed0, 10 ether, "settled epoch 0 keeps only Alice's 10");
        assertEq(received0, 10 ether, "epoch 0 received 10");
        assertEq(queue.userShares(address(token), 1, address(bob)), 10 ether, "Bob is in epoch 1");

        // The later withdraw no longer reverts: it settles epoch 1, and Bob claims his 10.
        bob.withdrawRemaining(queue);
        bob.claim(queue, 1);

        console.log("epoch after Bob's withdraw", queue.currentEpoch(address(token)));
        console.log("bob", token.balanceOf(address(bob)));
        console.log("queue", token.balanceOf(address(queue)));

        assertEq(token.balanceOf(address(bob)), 10 ether, "bob paid");
        assertEq(token.balanceOf(address(alice)), 10 ether, "alice paid");
        assertEq(token.balanceOf(address(queue)), 0, "nothing stuck");
        assertEq(queue.currentEpoch(address(token)), 2, "epoch 2 open");
    }

    /// The queue still works: a deposit-pool epoch settles and advances as before, an
    /// EigenLayer epoch can be queued only once and only with shares owed, and two
    /// EigenLayer epochs in a row each settle and pay their own withdrawers.
    function test_patched_epochsSettleAndPayInOrder() public {
        MockToken token = new MockToken();
        RioLRTWithdrawalQueue queue = new RioLRTWithdrawalQueue(token);
        User a = new User();
        User b = new User();
        User c = new User();
        token.mint(address(a), 5 ether);
        token.mint(address(b), 7 ether);
        token.mint(address(c), 3 ether);

        // Epoch 0: settled from the deposit pool, unchanged path.
        a.approveAndQueue(queue, token, 5 ether);
        queue.settleCurrentEpoch();
        assertEq(queue.currentEpoch(address(token)), 1, "deposit-pool settle advances");
        a.claim(queue, 0);
        assertEq(token.balanceOf(address(a)), 5 ether, "a paid");

        // Nothing owed in epoch 1 yet: it cannot be queued for EigenLayer.
        vm.expectRevert(RioLRTWithdrawalQueue.NO_SHARES_OWED_IN_EPOCH.selector);
        queue.queueCurrentEpochSettlement(bytes32(uint256(7)));

        // Epoch 1: queued for EigenLayer, then epoch 2 opens immediately.
        b.approveAndQueue(queue, token, 7 ether);
        queue.queueCurrentEpochSettlement(bytes32(uint256(7)));
        assertEq(queue.currentEpoch(address(token)), 2, "queue advances");
        // Epoch 2 is empty, so a second queue call cannot run on it.
        vm.expectRevert(RioLRTWithdrawalQueue.NO_SHARES_OWED_IN_EPOCH.selector);
        queue.queueCurrentEpochSettlement(bytes32(uint256(8)));

        // Epoch 2 collects c's request while epoch 1 waits for EigenLayer.
        c.approveAndQueue(queue, token, 3 ether);
        queue.settleEpochFromEigenLayer(1);
        vm.expectRevert(RioLRTWithdrawalQueue.EPOCH_ALREADY_SETTLED.selector);
        queue.settleEpochFromEigenLayer(1);
        queue.queueCurrentEpochSettlement(bytes32(uint256(9)));
        queue.settleEpochFromEigenLayer(2);
        assertEq(queue.currentEpoch(address(token)), 3, "epoch 3 open");

        b.claim(queue, 1);
        c.claim(queue, 2);
        assertEq(token.balanceOf(address(b)), 7 ether, "b paid from epoch 1");
        assertEq(token.balanceOf(address(c)), 3 ether, "c paid from epoch 2");
        assertEq(token.balanceOf(address(queue)), 0, "queue empty");
    }
}
