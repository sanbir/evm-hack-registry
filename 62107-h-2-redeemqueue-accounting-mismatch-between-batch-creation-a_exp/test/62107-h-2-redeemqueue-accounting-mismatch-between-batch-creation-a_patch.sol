// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RedeemQueue.handleReport
// keeps the _upperLookupRecent result instead of decrementing latestEligibleIndex,
// as Mellow shipped in flexible-vaults PR #11. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a.sol";

// Patch verification for finding 62107 (RedeemQueue batch vs claim timestamp mismatch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Mellow62107PatchTest is Test {
    /// Same attack, patched queue: the T+150 report now batches User1 and User2
    /// (20M shares). The exploit minted only 10M assets, so funding the batch
    /// underflows and the drain never happens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 asset = e.asset();
        RedeemQueue queue = e.queue();
        UserClaimer user1 = e.user1();
        UserClaimer user2 = e.user2();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // The run was rolled back: User2 holds nothing, User1 was not locked out of a
        // drained batch, and the queue still has no assets from this attack.
        assertEq(asset.balanceOf(address(user2)), 0, "user2 got nothing");
        assertEq(asset.balanceOf(address(user1)), 0, "user1 got nothing from the reverted run");
        assertEq(asset.balanceOf(address(queue)), 0, "queue holds no attack assets");
        assertEq(e.user2Received(), 0, "user2 claim never ran");
        assertEq(e.batch0Shares(), 0, "batch size never stored");
    }

    /// Honest redeemers still use the queue: a midpoint report batches every request
    /// at or before the report timestamp, those users claim in full, and a later
    /// request waits for the next report.
    function test_patched_eligibleRedeemersClaimFromSharedBatch() public {
        MockERC20 asset = new MockERC20("ASSET");
        RedeemQueue queue = new RedeemQueue(asset);
        UserClaimer user1 = new UserClaimer();
        UserClaimer user2 = new UserClaimer();
        UserClaimer user3 = new UserClaimer();

        queue.makeRedeem(address(user1), 10_000_000, 1_000_000);
        queue.makeRedeem(address(user2), 10_000_000, 1_000_100);
        queue.makeRedeem(address(user3), 10_000_000, 1_000_200);

        asset.mint(address(this), 30_000_000);
        asset.approve(address(queue), type(uint256).max);
        queue.handleReport(uint224(1e18), 1_000_150);

        (, uint256 batchShares) = queue.batchAt(0);
        assertEq(batchShares, 20_000_000, "user1 and user2 batched together");
        assertEq(asset.balanceOf(address(queue)), 20_000_000, "queue funded for both");

        uint32[] memory ts = new uint32[](1);
        ts[0] = 1_000_100;
        assertEq(user2.doClaim(queue, address(user2), ts), 10_000_000, "user2 claims own shares");
        assertEq(asset.balanceOf(address(user2)), 10_000_000, "user2 paid");

        ts[0] = 1_000_000;
        assertEq(user1.doClaim(queue, address(user1), ts), 10_000_000, "user1 still claims");
        assertEq(asset.balanceOf(address(user1)), 10_000_000, "user1 paid");

        ts[0] = 1_000_200;
        assertEq(user3.doClaim(queue, address(user3), ts), 0, "user3 waits for a later report");
        assertEq(asset.balanceOf(address(user3)), 0, "user3 unpaid yet");
        assertEq(asset.balanceOf(address(queue)), 0, "eligible claims emptied the batch");

        // A later report still batches the remaining request.
        queue.handleReport(uint224(1e18), 1_000_200);
        (, batchShares) = queue.batchAt(1);
        assertEq(batchShares, 10_000_000, "user3 batched on the next report");
        assertEq(asset.balanceOf(address(queue)), 10_000_000, "queue funded for user3");
    }
}
