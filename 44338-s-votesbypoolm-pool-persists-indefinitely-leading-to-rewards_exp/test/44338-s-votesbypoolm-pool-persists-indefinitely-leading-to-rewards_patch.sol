// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EscrowVoteManager.vote() records
// the lock's live voting power, and a pool's stored weight only counts for the epoch it was
// cast in (per-epoch vote tracking, the fix EYWA shipped after the MixBytes audit).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards.sol";

// Patch verification for finding 44338 (s_votesByPool persists after lock expiry).
// The control (the expired lock still directs 1000 reward on the original code) is the
// PoC's own test, test/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44338PatchTest is Test {
    uint256 internal constant WEEK = 1 weeks;

    /// Same run, patched manager: the expired lock has 0 live votes, so vote() reverts
    /// ZeroEntry, no weight is stored and the gauge is paid nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EscrowVoteManager mgr = e.mgr();
        RewardToken reward = e.reward();
        address gauge = address(e.gauge());

        vm.expectRevert(EscrowVoteManager.ZeroEntry.selector);
        e.run();

        assertEq(reward.balanceOf(gauge), 0, "gauge paid nothing");
        assertEq(mgr.s_votesByPool(gauge), 0, "no stored weight");
        assertEq(reward.balanceOf(address(mgr)), 0, "nothing minted to the manager");
        console2.log("patched gauge reward", reward.balanceOf(gauge));
        console2.log("patched stored weight", mgr.s_votesByPool(gauge));
    }

    /// The finding's real sequence, without the PoC's one-block shortcut: vote while the lock
    /// is live, let it expire. The vote is paid in its epoch; after expiry the next epoch's
    /// reward pays the pool nothing, and the expired lock cannot vote again.
    function test_patched_expiredVoteStopsDirectingRewards() public {
        (Escrow escrow, RewardToken reward, EscrowVoteManager mgr, address gauge) = _deploy();
        vm.warp(100 * WEEK); // start of an epoch
        escrow.createLock(1, 1000, block.timestamp + 10 days);
        mgr.vote(gauge, 1);
        assertEq(mgr.s_votesByPool(gauge), 1000, "live vote stored");

        reward.mint(address(mgr), 1000);
        mgr.notifyReward(gauge);
        assertEq(reward.balanceOf(gauge), 1000, "paid while the vote is current");

        vm.warp(102 * WEEK); // two epochs later, lock expired 4 days ago
        assertEq(escrow.getVotesByTokenId(1), 0, "lock expired");
        reward.mint(address(mgr), 1000);
        mgr.notifyReward(gauge);
        assertEq(reward.balanceOf(gauge), 1000, "no reward from the lapsed vote");
        assertEq(reward.balanceOf(address(mgr)), 1000, "reward stays undistributed");

        vm.expectRevert(EscrowVoteManager.ZeroEntry.selector);
        mgr.vote(gauge, 1);
    }

    /// Honest voters still direct rewards: live locks vote, the pool is paid the sum of their
    /// live power, and re-voting in a new epoch starts that epoch's weight from scratch.
    function test_patched_liveVotesStillDirectRewards() public {
        (Escrow escrow, RewardToken reward, EscrowVoteManager mgr, address gauge) = _deploy();
        vm.warp(200 * WEEK);
        escrow.createLock(1, 600, block.timestamp + 52 * WEEK);
        escrow.createLock(2, 400, block.timestamp + 52 * WEEK);
        mgr.vote(gauge, 1);
        mgr.vote(gauge, 2);
        assertEq(mgr.s_votesByPool(gauge), 1000, "600 + 400");

        reward.mint(address(mgr), 5000);
        mgr.notifyReward(gauge);
        assertEq(reward.balanceOf(gauge), 1000, "paid the epoch's weight");

        vm.warp(201 * WEEK); // next epoch: weight lapsed until re-cast
        mgr.notifyReward(gauge);
        assertEq(reward.balanceOf(gauge), 1000, "nothing without a new vote");
        mgr.vote(gauge, 1);
        assertEq(mgr.s_votesByPool(gauge), 600, "new epoch starts from 0");
        mgr.notifyReward(gauge);
        assertEq(reward.balanceOf(gauge), 1600, "re-cast vote is paid");
    }

    function _deploy() internal returns (Escrow escrow, RewardToken reward, EscrowVoteManager mgr, address gauge) {
        escrow = new Escrow();
        reward = new RewardToken();
        mgr = new EscrowVoteManager(escrow, reward);
        gauge = address(new Gauge());
    }
}
