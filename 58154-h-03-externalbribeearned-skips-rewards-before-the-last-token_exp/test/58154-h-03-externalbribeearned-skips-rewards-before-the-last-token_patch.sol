// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the reward loop in
// ExternalBribe.earned runs through `_endIndex` instead of stopping at `_endIndex - 1`,
// as Pashov's H-03 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the `earnedFixed` reference, the Exploit and the run it performs.
import {Exploit, ExternalBribe, RewardToken} from
    "../patch/src/test/58154-h-03-externalbribeearned-skips-rewards-before-the-last-token.sol";

// Patch verification for finding 58154 (KittenSwap H-03, ExternalBribe.earned skips the
// epoch of the checkpoint before the last one). The control (one epoch is skipped on the
// original code) is the PoC's own test,
// test/58154-h-03-externalbribeearned-skips-rewards-before-the-last-token_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58154PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant TOKEN_ID = 1;
    uint256 internal constant WEEK = 7 days;
    uint256 internal constant BASE = 100 * (7 days); // same epoch boundary as the Exploit
    uint256 internal constant BRIBE = 100e18;

    /// Same run, patched bribe: earned() now counts the middle epoch, so it equals the
    /// reference loop and the run's check that earned() falls short reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        ExternalBribe bribe = e.bribe();

        vm.expectRevert(bytes("no shortfall in earned()"));
        e.run();

        // The run was rolled back: nothing is marked as lost at the sink.
        assertEq(reward.balanceOf(SINK), 0, "no skipped reward marked");
        assertEq(e.skippedReward(), 0, "no shortfall recorded");

        // Rebuild exactly the state the run builds (3 epochs x 100e18 bribe, the voter's
        // 1e18 weight in each, supply 1e18) on the Exploit's own patched bribe.
        _fund(reward, bribe, BASE, 3);
        for (uint256 k; k < 3; k++) {
            bribe.seedBalanceCheckpoint(TOKEN_ID, BASE + k * WEEK + 100, 1e18);
            bribe.seedSupplyCheckpoint(BASE + k * WEEK + 100, 1e18);
        }
        uint256 got = bribe.earned(address(reward), TOKEN_ID);
        emit log_named_uint("patched earned()", got);
        emit log_named_uint("reference earnedFixed()", bribe.earnedFixed(address(reward), TOKEN_ID));
        assertEq(got, 2 * BRIBE, "epochs 1 and 2 both counted (was 100e18)");
        assertEq(got, bribe.earnedFixed(address(reward), TOKEN_ID), "no epoch skipped");
        assertEq(reward.balanceOf(address(bribe)), 3 * BRIBE, "bribes funded");
    }

    /// earned() still pays each finished epoch exactly once: a single checkpoint, three
    /// finished epochs, a partial share of supply, and two checkpoints in one epoch.
    function test_patched_earnedCountsEveryFinishedEpochOnce() public {
        RewardToken reward = new RewardToken();

        // 1) one checkpoint (_endIndex == 0, loop skipped): nothing until the epoch ends,
        //    then the full epoch through the post-loop block.
        ExternalBribe b1 = new ExternalBribe(reward);
        _fund(reward, b1, BASE, 1);
        b1.seedBalanceCheckpoint(TOKEN_ID, BASE + 100, 1e18);
        b1.seedSupplyCheckpoint(BASE + 100, 1e18);
        vm.warp(BASE + WEEK); // epoch not over yet
        assertEq(b1.earned(address(reward), TOKEN_ID), 0, "epoch not finished");
        vm.warp(BASE + WEEK + 1);
        assertEq(b1.earned(address(reward), TOKEN_ID), BRIBE, "single epoch paid once");

        // 2) three epochs, all finished: 300e18, each epoch counted exactly once
        //    (the vulnerable loop returns 200e18 here).
        ExternalBribe b2 = new ExternalBribe(reward);
        _fund(reward, b2, BASE, 3);
        for (uint256 k; k < 3; k++) {
            b2.seedBalanceCheckpoint(TOKEN_ID, BASE + k * WEEK + 100, 1e18);
            b2.seedSupplyCheckpoint(BASE + k * WEEK + 100, 1e18);
        }
        vm.warp(BASE + 3 * WEEK + 1);
        assertEq(b2.earned(address(reward), TOKEN_ID), 3 * BRIBE, "all three epochs, no double count");

        // 3) a quarter of the supply over two finished epochs: 25e18 per epoch.
        ExternalBribe b3 = new ExternalBribe(reward);
        _fund(reward, b3, BASE, 2);
        for (uint256 k; k < 2; k++) {
            b3.seedBalanceCheckpoint(TOKEN_ID, BASE + k * WEEK + 100, 1e18);
            b3.seedSupplyCheckpoint(BASE + k * WEEK + 100, 4e18);
        }
        assertEq(b3.earned(address(reward), TOKEN_ID), 50e18, "pro-rata share of both epochs");

        // 4) two checkpoints inside epoch 1 (weight 1e18 then 2e18, supply 2e18 at the
        //    epoch's end) and one in epoch 2: epoch 1 pays once at the final weight,
        //    epoch 2 pays once.
        ExternalBribe b4 = new ExternalBribe(reward);
        _fund(reward, b4, BASE, 2);
        b4.seedBalanceCheckpoint(TOKEN_ID, BASE + 100, 1e18);
        b4.seedSupplyCheckpoint(BASE + 100, 1e18);
        b4.seedBalanceCheckpoint(TOKEN_ID, BASE + 200, 2e18);
        b4.seedSupplyCheckpoint(BASE + 200, 2e18);
        b4.seedBalanceCheckpoint(TOKEN_ID, BASE + WEEK + 100, 1e18);
        b4.seedSupplyCheckpoint(BASE + WEEK + 100, 1e18);
        assertEq(b4.earned(address(reward), TOKEN_ID), 2 * BRIBE, "epoch 1 once at final weight + epoch 2");

        // the patched earned() agrees with the reference loop in every case
        assertEq(b1.earned(address(reward), TOKEN_ID), b1.earnedFixed(address(reward), TOKEN_ID), "b1");
        assertEq(b2.earned(address(reward), TOKEN_ID), b2.earnedFixed(address(reward), TOKEN_ID), "b2");
        assertEq(b3.earned(address(reward), TOKEN_ID), b3.earnedFixed(address(reward), TOKEN_ID), "b3");
        assertEq(b4.earned(address(reward), TOKEN_ID), b4.earnedFixed(address(reward), TOKEN_ID), "b4");
    }

    function _fund(RewardToken reward, ExternalBribe bribe, uint256 firstEpoch, uint256 epochs) internal {
        reward.mint(address(this), epochs * BRIBE);
        reward.approve(address(bribe), type(uint256).max);
        for (uint256 k; k < epochs; k++) {
            bribe.notifyRewardAmountAt(address(reward), firstEpoch + k * WEEK, BRIBE);
        }
    }
}
