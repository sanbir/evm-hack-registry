// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancelRedeemRequest() no longer
// supports async cancellation. It no longer sets pendingCancelRedeemRequest; it reverts with
// CancelRedeemRequestFailed() when the strategy will not cancel now, and otherwise removes the
// request from the queue at once. This is the change Accountable shipped (commit 2eeb273;
// deployed AccountableAsyncRedeemVault). Everything else, including the Exploit, is
// byte-for-byte the vulnerable file.
import "../patch/src/test/62970-critical-dos-in-queue-processing-if-async-cancellations-are.sol";

// Patch verification for finding 62970 (async cancel bricks the redemption queue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62970-critical-dos-in-queue-processing-if-async-cancellations-are_exp.sol.
//
// Run offline: forge test --offline -vv
contract AsyncCancelQueueDosPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER_A = 0x000000000000000000000000000000000000aaaa;
    address internal constant USER_B = 0x000000000000000000000000000000000000BbBB;

    uint256 internal constant A_SHARES = 50 ether;
    uint256 internal constant B_SHARES = 100 ether;

    /// Same attack, patched vault. Part 1: the Exploit's run() reverts at A's async cancel,
    /// so no DoS is recorded and no frozen shares are minted to the SINK.
    /// Part 2: the same steps one by one on a patched vault the test keeps, to show the
    /// queue state afterwards: the refused cancel leaves no pending-cancel flag and the
    /// queue drains, paying out B's 100 shares.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(AccountableAsyncRedeemVault.CancelRedeemRequestFailed.selector);
        e.run();
        assertFalse(e.dosConfirmed(), "no DoS recorded");
        assertEq(e.frozenShares(), 0, "no frozen shares");
        assertEq(e.vaultAddr(), address(0), "run() rolled back entirely");

        // Step by step: same strategy, same users, same amounts, same order.
        AsyncStrategy async = new AsyncStrategy();
        AccountableAsyncRedeemVault v = new AccountableAsyncRedeemVault(async);
        v.requestRedeem(A_SHARES, USER_A);
        v.requestRedeem(B_SHARES, USER_B);

        vm.expectRevert(AccountableAsyncRedeemVault.CancelRedeemRequestFailed.selector);
        v.cancelRedeemRequest(1, USER_A);
        assertFalse(v.pendingCancelRedeemRequest(USER_A), "no lingering pending-cancel flag");
        assertEq(v.pendingRedeemRequest(USER_A), A_SHARES, "A's request is still an ordinary one");

        // Processing no longer reverts: both requests are served and the head advances.
        v.processUpToShares(type(uint256).max);
        assertEq(v.pendingRedeemRequest(USER_A), 0, "A processed");
        assertEq(v.pendingRedeemRequest(USER_B), 0, "B processed: nothing frozen");
        assertEq(v.nextRequestId(), v.lastRequestId(), "queue fully drained");
    }

    /// A strategy that can cancel at once still cancels: A's request leaves the queue,
    /// no flag is left behind, and B behind it is processed.
    function test_patched_syncCancelStillWorks() public {
        SyncStrategy sync = new SyncStrategy();
        AccountableAsyncRedeemVault v = new AccountableAsyncRedeemVault(sync);
        v.requestRedeem(A_SHARES, USER_A);
        v.requestRedeem(B_SHARES, USER_B);

        v.cancelRedeemRequest(1, USER_A);
        assertEq(v.pendingRedeemRequest(USER_A), 0, "A's cancel reduced its shares");
        assertFalse(v.pendingCancelRedeemRequest(USER_A), "no pending-cancel flag");
        (,, bool fulfilled) = v.requests(1);
        assertTrue(fulfilled, "A's request left the queue");

        v.processUpToShares(type(uint256).max);
        assertEq(v.pendingRedeemRequest(USER_B), 0, "B processed");
        assertEq(v.nextRequestId(), v.lastRequestId(), "queue fully drained");
    }

    /// Ordinary queue processing is unchanged: a partial pass stops at the share cap and
    /// a second pass finishes the queue.
    function test_patched_queueProcessingUnchanged() public {
        AccountableAsyncRedeemVault v = new AccountableAsyncRedeemVault(new AsyncStrategy());
        v.requestRedeem(A_SHARES, USER_A);
        v.requestRedeem(B_SHARES, USER_B);

        v.processUpToShares(A_SHARES);
        assertEq(v.pendingRedeemRequest(USER_A), 0, "A processed within the cap");
        assertEq(v.pendingRedeemRequest(USER_B), B_SHARES, "B waits for the next pass");
        assertEq(v.nextRequestId(), 2, "head at B");

        v.processUpToShares(type(uint256).max);
        assertEq(v.pendingRedeemRequest(USER_B), 0, "B processed");
        assertEq(v.nextRequestId(), v.lastRequestId(), "queue fully drained");
    }
}
