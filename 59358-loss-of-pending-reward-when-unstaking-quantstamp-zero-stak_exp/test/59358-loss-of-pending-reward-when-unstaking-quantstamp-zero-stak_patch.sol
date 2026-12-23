// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingERC20.unstake() only
// settles and deletes the Staker struct on a non-exit full unstake. An exit just lowers
// amountStaked and keeps owedRewards in the struct for a later claim, the fix Zero shipped
// in zModules commit 2557a39. The Exploit runs the same attack; in this copy its harm
// marker counts only the rewards actually wiped (owed before the exit, minus what is still
// on record, minus what was paid), which is 100e18 on the original code and 0 here.
import "../patch/src/test/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak.sol";

// Patch verification for finding 59358 (Quantstamp / Zero Staking: loss of pending reward
// when unstaking with exit = true). The control (the rewards are wiped on the original code)
// is the PoC's own test, test/59358-loss-of-pending-reward-when-unstaking-quantstamp-zero-stak_exp.sol.
//
// Run offline: forge test --offline -vv
contract LossOfPendingRewardPatchTest is Test {
    uint256 internal constant STAKE = 1_000e18;
    uint256 internal constant POOL = 1_000_000e18;

    /// Same attack, patched StakingERC20: the full exit returns the principal and keeps
    /// the 100e18 owed rewards on record; a later claim pays them in full.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        // run() creates: STAKE token (nonce 1), REWARD token (nonce 2), StakingERC20 (nonce 3).
        MiniToken rewardsToken = MiniToken(vm.computeCreateAddress(address(e), 2));
        StakingERC20 staking = StakingERC20(vm.computeCreateAddress(address(e), 3));
        MiniToken marker = MiniToken(vm.computeCreateAddress(address(e), 4));

        assertEq(e.lostRewards(), 100e18, "100e18 accrued before the exit");
        assertEq(e.stakedReturned(), STAKE, "principal returned");
        assertEq(e.rewardsReceived(), 0, "exit pays no rewards in the same call (by design)");

        // The harm does not happen: owedRewards survives the full exit.
        (uint256 amountStaked, uint256 owedRewards,) = staking.stakers(address(e));
        assertEq(amountStaked, 0, "nothing staked any more");
        assertEq(owedRewards, 100e18, "owedRewards kept, not wiped");
        assertEq(staking.pendingRewards(address(e)), 100e18, "still claimable");
        assertEq(rewardsToken.balanceOf(address(staking)), POOL, "reward pool still holds them");
        assertEq(marker.balanceOf(address(0xD00d)), 0, "LOST-REWARDS marker: nothing wiped");

        // ...and the staker can collect them later (non-exit unstake of 0 settles and deletes).
        vm.prank(address(e));
        staking.unstake(0, false);
        assertEq(rewardsToken.balanceOf(address(e)), 100e18, "user finally receives all 100e18");
        (, owedRewards,) = staking.stakers(address(e));
        assertEq(owedRewards, 0, "settled");
    }

    function _setUp() internal returns (MiniToken stakingToken, MiniToken rewardsToken, StakingERC20 staking) {
        stakingToken = new MiniToken("STAKE");
        rewardsToken = new MiniToken("REWARD");
        staking = new StakingERC20(stakingToken, rewardsToken);
        stakingToken.mint(address(this), STAKE);
        stakingToken.approve(address(staking), STAKE);
        rewardsToken.mint(address(staking), POOL);
        staking.stake(STAKE);
    }

    /// The normal full unstake (exit = false) still pays the owed rewards and clears the struct.
    function test_patched_fullUnstakePaysRewards() public {
        (MiniToken stakingToken, MiniToken rewardsToken, StakingERC20 staking) = _setUp();
        staking.warp(100);

        staking.unstake(STAKE, false);

        assertEq(stakingToken.balanceOf(address(this)), STAKE, "principal returned");
        assertEq(rewardsToken.balanceOf(address(this)), 100e18, "100e18 rewards paid");
        (uint256 amountStaked, uint256 owedRewards, uint256 lastUpdated) = staking.stakers(address(this));
        assertEq(amountStaked + owedRewards + lastUpdated, 0, "struct deleted");
    }

    /// Partial exit, then a full exit: rewards keep accruing on what is still staked and
    /// nothing is lost; one later claim pays the full 80e18 (50 s + 30 s at 1e18/s).
    function test_patched_partialThenFullExitKeepsAllRewards() public {
        (MiniToken stakingToken, MiniToken rewardsToken, StakingERC20 staking) = _setUp();
        staking.warp(50);
        staking.unstake(STAKE / 2, true); // 50e18 accrued, kept
        staking.warp(30);
        staking.unstake(STAKE / 2, true); // +30e18, kept; nothing staked now

        (uint256 amountStaked, uint256 owedRewards,) = staking.stakers(address(this));
        assertEq(amountStaked, 0, "fully exited");
        assertEq(owedRewards, 80e18, "50e18 + 30e18 kept");
        assertEq(stakingToken.balanceOf(address(this)), STAKE, "principal returned");

        staking.warp(1_000); // nothing staked: no further accrual
        staking.unstake(0, false);
        assertEq(rewardsToken.balanceOf(address(this)), 80e18, "all 80e18 paid on the later claim");
        (, owedRewards,) = staking.stakers(address(this));
        assertEq(owedRewards, 0, "settled");
    }
}
