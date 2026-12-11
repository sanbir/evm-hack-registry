// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): commit() requires
// toBlock >= fromBlock, the check Subsquid shipped for Pashov H-01. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/31546-h-01-missing-check-on-toblock-allows-distributors-to-change.sol";

// Patch verification for finding 31546 (toBlock 0 resets lastBlockRewarded).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31546-h-01-missing-check-on-toblock-allows-distributors-to-change_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31546PatchTest is Test {
    uint256 internal constant WORKER = 1;

    /// Same attack, patched contract: the 1-to-0 commit reverts, nothing is credited
    /// and the reward contract keeps its 200 SQD.
    function test_patched_exploitBlocked() public {
        vm.roll(10);
        Exploit e = new Exploit();
        SQD token = e.token();
        DistributedRewardsDistribution rewards = e.rewards();
        assertEq(token.balanceOf(address(rewards)), 200e18, "setup: reward contract funded");

        vm.expectRevert(bytes("toBlock before fromBlock"));
        e.run();

        assertEq(rewards.claimableOf(WORKER), 0, "nothing credited");
        assertEq(rewards.lastBlockRewarded(), 0, "no distribution happened");
        assertEq(token.balanceOf(address(e)), 0, "worker was paid nothing");
        assertEq(token.balanceOf(address(rewards)), 200e18, "reward contract keeps 200 SQD");
    }

    /// Honest flow still works: consecutive spans [1, 5] and [6, 9] each pay one
    /// epoch, a second commit of the first span is rejected, and the claim pays 200.
    function test_patched_sequentialSpansPayEachEpochOnce() public {
        vm.roll(10);
        (SQD token, DistributedRewardsDistribution rewards) = _deploy();
        (uint256[] memory r, uint256[] memory w, uint256[] memory s) = _payload(1);

        rewards.commit(1, 5, r, w, s);
        assertEq(rewards.claimableOf(WORKER), 100e18, "first span credited");
        assertEq(rewards.lastBlockRewarded(), 5, "cursor advanced to 5");

        // Re-paying blocks 1..5 with a different payload is rejected by the sequential rule.
        (uint256[] memory r2, uint256[] memory w2, uint256[] memory s2) = _payload(2);
        vm.expectRevert(bytes("Not all blocks covered"));
        rewards.commit(1, 5, r2, w2, s2);

        rewards.commit(6, 9, r, w, s);
        assertEq(rewards.claimableOf(WORKER), 200e18, "second span credited");
        assertEq(rewards.lastBlockRewarded(), 9, "cursor advanced to 9");

        assertEq(rewards.claim(WORKER), 200e18, "two spans claimed");
        assertEq(token.balanceOf(address(this)), 200e18, "worker paid two epochs");
        assertEq(token.balanceOf(address(rewards)), 0, "reward contract paid out exactly two epochs");
    }

    /// Backwards spans revert once the cursor has advanced, and single-block spans
    /// (allowed by the shipped >= check) still distribute and advance the cursor.
    function test_patched_backwardsSpansRejected() public {
        vm.roll(10);
        (, DistributedRewardsDistribution rewards) = _deploy();
        (uint256[] memory r, uint256[] memory w, uint256[] memory s) = _payload(1);

        vm.expectRevert(bytes("toBlock before fromBlock"));
        rewards.commit(1, 0, r, w, s);
        vm.expectRevert(bytes("toBlock before fromBlock"));
        rewards.commit(5, 2, r, w, s);
        assertEq(rewards.lastBlockRewarded(), 0, "cursor untouched");

        rewards.commit(1, 1, r, w, s);
        assertEq(rewards.lastBlockRewarded(), 1, "single-block span advances the cursor");
        vm.expectRevert(bytes("toBlock before fromBlock"));
        rewards.commit(2, 0, r, w, s);
        rewards.commit(2, 2, r, w, s);
        assertEq(rewards.lastBlockRewarded(), 2, "next single-block span");
        assertEq(rewards.claimableOf(WORKER), 200e18, "two one-block spans credited once each");
    }

    function _deploy() internal returns (SQD token, DistributedRewardsDistribution rewards) {
        token = new SQD();
        rewards = new DistributedRewardsDistribution(address(token), address(this));
        token.mint(address(rewards), 200e18);
    }

    function _payload(uint256 n)
        internal
        pure
        returns (uint256[] memory recipients, uint256[] memory workerRewards, uint256[] memory stakerRewards)
    {
        recipients = new uint256[](n);
        workerRewards = new uint256[](n);
        stakerRewards = new uint256[](n);
        recipients[0] = WORKER;
        workerRewards[0] = 100e18;
    }
}
