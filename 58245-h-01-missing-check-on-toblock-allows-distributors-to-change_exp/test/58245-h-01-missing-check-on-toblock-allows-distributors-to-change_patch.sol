// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): commit() rejects a block span
// whose toBlock is before its fromBlock (the check Subsquid shipped in the fixes review
// commit 4bcd8ee) and a span ending at block 0 (our hardening: with only the shipped line,
// [0, 0] still resets lastBlockRewarded to its 0 sentinel and can be replayed). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58245-h-01-missing-check-on-toblock-allows-distributors-to-change.sol";

// Patch verification for finding 58245 (Subsquid H-01, missing toBlock >= fromBlock check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58245-h-01-missing-check-on-toblock-allows-distributors-to-change_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58245PatchTest is Test {
    uint256 internal constant WORKER_ID = 42;
    uint256 internal constant R = 1000e18;
    uint256 internal constant RESERVE = 5000e18;

    /// Same attack, patched commit(): the first degenerate commit [1, 0] reverts, so
    /// lastBlockRewarded is never pinned to 0 and nothing is credited or claimed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DistributedRewardsDistribution dist = e.vuln();
        RewardToken sqd = e.rewardToken();
        assertEq(sqd.balanceOf(address(dist)), RESERVE, "setup: reserve funded");

        vm.expectRevert(bytes("toBlock before fromBlock"));
        e.run();

        // No entitlement was minted and the shared reserve is untouched.
        assertEq(dist.claimable(WORKER_ID), 0, "worker credited nothing");
        assertEq(dist.lastBlockRewarded(), 0, "no distribution recorded");
        assertEq(sqd.balanceOf(address(dist)), RESERVE, "reserve intact");
        assertEq(sqd.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.profit(), 0, "no profit");
        emit log_named_uint("reserve after blocked attack (wei)", sqd.balanceOf(address(dist)));
    }

    /// Honest flow still works: sequential spans (including a one-block span) are
    /// distributed and claimable, and replaying an already-rewarded span is refused.
    function test_patched_sequentialDistributionsStillWork() public {
        RewardToken sqd = new RewardToken();
        Staking staking = new Staking();
        DistributedRewardsDistribution dist = new DistributedRewardsDistribution(new Router(staking), sqd);
        sqd.mint(address(dist), RESERVE);
        dist.addDistributor(address(this));
        vm.roll(100);

        uint256[] memory recipients = new uint256[](1);
        recipients[0] = WORKER_ID;
        uint256[] memory workerRewards = new uint256[](1);
        workerRewards[0] = R;
        uint256[] memory stakerRewards = new uint256[](1);
        stakerRewards[0] = 7;

        dist.commit(1, 10, recipients, workerRewards, stakerRewards);
        assertEq(dist.lastBlockRewarded(), 10, "first span recorded");
        dist.commit(11, 20, recipients, workerRewards, stakerRewards);
        assertEq(dist.lastBlockRewarded(), 20, "second span recorded");
        dist.commit(21, 21, recipients, workerRewards, stakerRewards); // one-block span is valid
        assertEq(dist.lastBlockRewarded(), 21, "one-block span recorded");
        assertEq(dist.claimable(WORKER_ID), 3 * R, "one reward per span");
        assertEq(staking.stakerClaimable(WORKER_ID), 21, "staker leg credited per span");

        // An inverted span is rejected, and an already-rewarded span cannot be replayed.
        stakerRewards[0] = 8; // fresh commitment hash
        vm.expectRevert(bytes("toBlock before fromBlock"));
        dist.commit(22, 0, recipients, workerRewards, stakerRewards);
        vm.expectRevert(bytes("Not all blocks covered"));
        dist.commit(1, 10, recipients, workerRewards, stakerRewards);

        uint256 paid = dist.claim(WORKER_ID, address(0xBEEF));
        assertEq(paid, 3 * R, "claim pays the legitimate total");
        assertEq(sqd.balanceOf(address(0xBEEF)), 3 * R, "worker received 3000 SQD");
        assertEq(sqd.balanceOf(address(dist)), RESERVE - 3 * R, "reserve pays exactly once per span");
    }

    /// The degenerate span [0, 0] passes `toBlock >= fromBlock` but would reset
    /// lastBlockRewarded to 0 (the "nothing distributed yet" sentinel), so it could be
    /// committed again and again with a fresh hash. The patched commit() refuses it,
    /// while an honest first span that starts at block 0 still works.
    function test_patched_zeroSpanReplayRefused() public {
        RewardToken sqd = new RewardToken();
        Staking staking = new Staking();
        DistributedRewardsDistribution dist = new DistributedRewardsDistribution(new Router(staking), sqd);
        sqd.mint(address(dist), RESERVE);
        dist.addDistributor(address(this));
        vm.roll(100);

        uint256[] memory recipients = new uint256[](1);
        recipients[0] = WORKER_ID;
        uint256[] memory workerRewards = new uint256[](1);
        workerRewards[0] = R;
        uint256[] memory stakerRewards = new uint256[](1);

        // Five attempts at [0, 0], each with a different staker leg (fresh commitment hash):
        // on the shipped-line-only code all five pass and credit 5000 SQD.
        for (uint256 i; i < 5; i++) {
            stakerRewards[0] = i;
            vm.expectRevert(bytes("Zero toBlock"));
            dist.commit(0, 0, recipients, workerRewards, stakerRewards);
        }
        assertEq(dist.claimable(WORKER_ID), 0, "[0, 0] credits nothing");
        assertEq(dist.lastBlockRewarded(), 0, "no distribution recorded");
        assertEq(sqd.balanceOf(address(dist)), RESERVE, "reserve intact");

        // A real first span starting at block 0 is still accepted, exactly once.
        stakerRewards[0] = 9;
        dist.commit(0, 5, recipients, workerRewards, stakerRewards);
        assertEq(dist.lastBlockRewarded(), 5, "first span recorded");
        stakerRewards[0] = 10;
        vm.expectRevert(bytes("Zero toBlock"));
        dist.commit(0, 0, recipients, workerRewards, stakerRewards);
        vm.expectRevert(bytes("Not all blocks covered"));
        dist.commit(0, 5, recipients, workerRewards, stakerRewards);

        uint256 paid = dist.claim(WORKER_ID, address(0xBEEF));
        assertEq(paid, R, "one reward for one span");
        assertEq(sqd.balanceOf(address(dist)), RESERVE - R, "reserve paid exactly once");
        emit log_named_uint("reserve after [0,0] attempts + one honest span (wei)", sqd.balanceOf(address(dist)));
    }
}
