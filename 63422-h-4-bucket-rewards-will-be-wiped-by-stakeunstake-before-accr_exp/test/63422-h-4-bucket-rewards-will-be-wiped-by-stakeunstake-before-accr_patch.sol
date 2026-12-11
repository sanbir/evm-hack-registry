// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperDCAStaking settles a bucket's
// pending delta into `pendingReward` before stake/unstake resets `lastRewardIndex`, and
// accrueReward pays `pendingReward` plus the new delta (Super DCA PR #41). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr.sol";

// Patch verification for finding 63422 (Super DCA H-4: bucket rewards wiped by stake/unstake
// before accrueReward). The control (the rewards are wiped on the original code) is the PoC's
// own test, test/63422-h-4-bucket-rewards-will-be-wiped-by-stakeunstake-before-accr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63422PatchTest is Test {
    address internal constant TOKEN_A = address(0xA);
    uint256 internal constant RATE = 1e15; // same rate as the Exploit

    /// Same run, patched staking: the 1-wei unstake no longer wipes the bucket's pending
    /// rewards, accrueReward pays the full 100 s worth, and the run's check that it paid 0 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SuperDCAStaking staking = e.staking();
        MockERC20 dca = e.dca();

        vm.expectRevert(bytes("pending bucket rewards wiped by unstake reset"));
        e.run();

        // The run was rolled back.
        assertEq(e.paid(), 0, "no paid recorded");
        assertEq(staking.totalStakedAmount(), 0, "nothing staked");
        assertEq(dca.balanceOf(address(staking)), 0, "no DCA in staking");

        // The same sequence, with this test as the gauge: stake 100e18, 100 s of rewards,
        // unstake 1 wei right before accrueReward. The patched bucket still pays 100 * rate.
        (MockERC20 dca2, SuperDCAStaking s2) = _deploy();
        dca2.mint(address(this), 100e18);
        dca2.approve(address(s2), type(uint256).max);
        s2.stake(TOKEN_A, 100e18);
        s2.forceAdvance(100);
        uint256 expectedMint = 100 * RATE;
        s2.unstake(TOKEN_A, 1);
        assertEq(s2.lastRewardIndexOf(TOKEN_A), s2.rewardIndex(), "index still reset by unstake");
        (,, uint256 pending) = s2.tokenRewardInfoOf(TOKEN_A);
        assertEq(pending, expectedMint, "delta settled into pendingReward");

        uint256 paid = s2.accrueReward(TOKEN_A);
        assertEq(paid, expectedMint, "full 100 s of rewards paid, not 0");
        console2.log("patched accrueReward after unstake (wei):");
        console2.log(paid);
    }

    /// Honest flow on the patched staking: rewards across several stake/unstake calls are
    /// paid exactly once, nothing is double-counted, and unstake returns the tokens.
    function test_patched_stakeUnstakeAccrueFlow() public {
        (MockERC20 dca, SuperDCAStaking s) = _deploy();
        dca.mint(address(this), 300e18);
        dca.approve(address(s), type(uint256).max);

        // No stake, no rewards: accrue pays 0.
        assertEq(s.accrueReward(TOKEN_A), 0, "empty bucket");

        s.stake(TOKEN_A, 100e18);
        s.forceAdvance(50); // +50 * RATE
        s.stake(TOKEN_A, 100e18); // settles 50 * RATE
        s.forceAdvance(30); // +30 * RATE
        s.unstake(TOKEN_A, 50e18); // settles 30 * RATE
        s.forceAdvance(20); // +20 * RATE, still pending as delta

        assertEq(s.accrueReward(TOKEN_A), 100 * RATE, "50 + 30 + 20 seconds paid");
        assertEq(s.accrueReward(TOKEN_A), 0, "paid once: second accrue pays 0");
        (uint256 staked,, uint256 pending) = s.tokenRewardInfoOf(TOKEN_A);
        assertEq(staked, 150e18, "bucket stake");
        assertEq(pending, 0, "pendingReward cleared");

        // Unstake the rest: tokens come back; no new rewards after accrue.
        s.unstake(TOKEN_A, 150e18);
        assertEq(dca.balanceOf(address(this)), 300e18, "all DCA returned");
        assertEq(s.totalStakedAmount(), 0, "nothing staked");
        assertEq(s.accrueReward(TOKEN_A), 0, "nothing left to pay");
    }

    function _deploy() internal returns (MockERC20 dca, SuperDCAStaking s) {
        dca = new MockERC20("SuperDCA", "DCA");
        s = new SuperDCAStaking(dca, RATE); // gauge = this test (constructor msg.sender)
    }
}
