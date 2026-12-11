// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// AccountableAsyncRedeemVault.fulfillCancelRedeemRequest() caches pendingRedeemRequest
// before _fulfillCancelRedeemRequest() zeroes it and passes the cached value to _reduce(),
// the fix Accountable shipped in commit 84946dd. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the calls it makes.
import {
    Exploit,
    AccountableAsyncRedeemVault,
    RedeemQueueVaultBase
} from "../patch/src/test/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de.sol";

// Patch verification for finding 62969 (fulfillCancelRedeemRequest de-syncs the redeem queue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de_exp.sol.
//
// Run offline: forge test --offline -vv
contract FulfillCancelRedeemQueuePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = 0x0000000000000000000000000000000000000B0b;
    address internal constant OTHER = 0x0000000000000000000000000000000000000C0C;
    uint256 internal constant REDEEM_SHARES = 100 ether;

    /// Same attack, patched vault: the cancel removes the request, so the stale queue entry
    /// the exploit relies on never exists and its run reverts on its own desync check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("request should remain stale in queue"));
        e.run();

        // The whole run was rolled back: no queue DoS was recorded, nothing marked at the SINK.
        assertFalse(e.dosConfirmed(), "no DoS recorded");
        assertEq(e.sinkMarkerBalance(), 0, "no frozen shares marked");

        // The same calls step by step on the patched vault: the queue is clean and keeps working.
        AccountableAsyncRedeemVault vault = new AccountableAsyncRedeemVault(address(this));
        vault.requestRedeem(REDEEM_SHARES, USER);
        vault.cancelRedeemRequest(vault.getRequestId(USER), USER);
        vault.fulfillCancelRedeemRequest(USER);

        assertEq(vault.getRequestShares(USER), 0, "cancelled request removed from the queue");
        assertEq(vault.getRequestId(USER), 0, "request id cleared");
        assertEq(vault.getPendingRedeem(USER), 0, "pending zeroed");
        assertEq(vault.totalQueuedShares(), 0, "totalQueuedShares in sync");

        // Processing no longer reverts, and a later redeemer is served.
        vault.processUpToShares(type(uint256).max);
        vault.requestRedeem(50 ether, OTHER);
        vault.processUpToShares(type(uint256).max);
        assertEq(vault.getPendingRedeem(OTHER), 0, "later request fulfilled");
        assertEq(vault.getRequestShares(OTHER), 0, "later request left the queue");
        assertEq(vault.totalQueuedShares(), 0, "queue empty");
    }

    /// Normal queue flow with an async cancel in front: the cancelled request leaves the queue
    /// with its shares, the next redeemer behind it is fulfilled, and only the operator can
    /// finalise a cancel.
    function test_patched_cancelThenProcessServesNextRedeemer() public {
        AccountableAsyncRedeemVault vault = new AccountableAsyncRedeemVault(address(this));
        vault.requestRedeem(REDEEM_SHARES, USER); // request 1
        vault.requestRedeem(40 ether, OTHER); // request 2
        vault.requestRedeem(10 ether, OTHER); // tops up request 2
        assertEq(vault.totalQueuedShares(), 150 ether, "both requests queued");

        vault.cancelRedeemRequest(vault.getRequestId(USER), USER);

        vm.prank(USER);
        vm.expectRevert(RedeemQueueVaultBase.NotAuthorized.selector);
        vault.fulfillCancelRedeemRequest(USER);

        vault.fulfillCancelRedeemRequest(USER);
        assertEq(vault.getRequestShares(USER), 0, "cancelled request deleted");
        assertEq(vault.totalQueuedShares(), 50 ether, "only OTHER's 50 shares still queued");
        assertEq(vault.getRequestShares(OTHER), 50 ether, "OTHER's request untouched");
        assertEq(vault.getPendingRedeem(OTHER), 50 ether, "OTHER still pending");

        vault.processUpToShares(type(uint256).max);
        assertEq(vault.getPendingRedeem(OTHER), 0, "OTHER fulfilled");
        assertEq(vault.getRequestShares(OTHER), 0, "OTHER's request left the queue");
        assertEq(vault.totalQueuedShares(), 0, "queue empty");
    }
}
