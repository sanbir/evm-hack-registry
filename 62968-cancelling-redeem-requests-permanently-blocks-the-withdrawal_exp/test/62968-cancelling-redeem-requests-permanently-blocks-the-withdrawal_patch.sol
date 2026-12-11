// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in processUpToShares and
// processUpToRequestId, a request that returns shares_ == 0 but processed_ == true (a
// deleted entry) now advances nextRequestId and the loop continues, as Cyfrin recommended
// and Accountable fixed. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal.sol";

// Patch verification for finding 62968 (a cancelled head request deadlocks the
// AccountableWithdrawalQueue). The control (the queue deadlocks on the original code) is
// the PoC's own test,
// test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal_exp.sol.
//
// Run offline: forge test --offline -vv
contract AccountableQueuePatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant CHARLIE = address(0xC4A12E);

    /// Same run, patched queue: processing skips Alice's deleted head and fills Charlie,
    /// so the exploit's check that processing did nothing fails and the run reverts.
    /// Replaying the same steps outside the exploit shows Charlie's 500e6 become claimable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AccountableWithdrawalQueue q = e.queue();

        vm.expectRevert(bytes("deadlock: processing must do nothing"));
        e.run();

        // The same sequence the exploit performs, step by step.
        q.seedLiquidity(1000e6);
        uint128 headId = q.requestRedeem(1, ALICE);
        q.cancelRedeemRequest(headId, ALICE);
        (uint128 nextId,) = q.queue();
        assertEq(nextId, 1, "cancel still leaves the head pointer on the deleted entry");
        uint128 tailId = q.requestRedeem(500e6, CHARLIE);
        assertEq(tailId, 2, "tail id");

        uint256 used = q.processUpToShares(type(uint256).max);

        assertEq(used, 500e6, "processing fills Charlie");
        assertEq(q.claimableAssets(CHARLIE), 500e6, "Charlie's redeem is claimable");
        assertEq(q.pendingShares(CHARLIE), 0, "nothing left pending");
        (nextId,) = q.queue();
        assertEq(nextId, 3, "head moved past the deleted entry and Charlie");
        assertEq(q.liquidity(), 500e6, "500e6 of liquidity left");
    }

    /// processUpToRequestId skips a deleted head too.
    function test_patched_processUpToRequestIdSkipsDeletedHead() public {
        AccountableWithdrawalQueue q = new AccountableWithdrawalQueue();
        q.seedLiquidity(1000e6);
        uint128 headId = q.requestRedeem(1, ALICE);
        q.cancelRedeemRequest(headId, ALICE);
        q.requestRedeem(500e6, CHARLIE);

        (uint256 sharesOut, uint256 assetsOut) = q.processUpToRequestId(2);

        assertEq(sharesOut, 500e6, "Charlie's shares processed");
        assertEq(assetsOut, 500e6, "Charlie's assets processed");
        assertEq(q.claimableAssets(CHARLIE), 500e6, "Charlie claimable");
        (uint128 nextId,) = q.queue();
        assertEq(nextId, 3, "head advanced");
    }

    /// FIFO order and the liquidity stop are unchanged: a request that cannot be funded
    /// (processed_ == false) still stops the loop and keeps the head on it; a cancelled
    /// request in the middle of the queue is skipped once processing reaches it.
    function test_patched_fifoAndLiquidityStopStillWork() public {
        address bob = address(0xB0B);
        address dave = address(0xDA7E);
        AccountableWithdrawalQueue q = new AccountableWithdrawalQueue();
        q.seedLiquidity(300e6);
        q.requestRedeem(200e6, ALICE); // id 1
        uint128 bobId = q.requestRedeem(50e6, bob); // id 2
        q.requestRedeem(400e6, CHARLIE); // id 3
        q.requestRedeem(10e6, dave); // id 4
        q.cancelRedeemRequest(bobId, bob);

        // Alice filled, Bob's cancelled slot skipped, Charlie (400e6) exceeds the 100e6 left.
        uint256 used = q.processUpToShares(type(uint256).max);
        assertEq(used, 200e6, "only Alice filled");
        assertEq(q.claimableAssets(ALICE), 200e6, "Alice claimable");
        assertEq(q.claimableAssets(bob), 0, "Bob cancelled, nothing claimable");
        assertEq(q.claimableAssets(CHARLIE), 0, "Charlie waits for liquidity");
        assertEq(q.claimableAssets(dave), 0, "Dave stays behind Charlie (FIFO)");
        (uint128 nextId,) = q.queue();
        assertEq(nextId, 3, "head stops on Charlie, not past him");

        // More liquidity arrives: Charlie, then Dave.
        q.seedLiquidity(400e6);
        used = q.processUpToShares(type(uint256).max);
        assertEq(used, 410e6, "Charlie and Dave filled");
        assertEq(q.claimableAssets(CHARLIE), 400e6, "Charlie claimable");
        assertEq(q.claimableAssets(dave), 10e6, "Dave claimable");
        (nextId,) = q.queue();
        assertEq(nextId, 5, "queue drained");
        assertEq(q.liquidity(), 90e6, "liquidity accounted");
    }
}
