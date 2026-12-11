// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge.earned multiplies the
// reward-per-token delta by the staked balance, balances[account], instead of getUserWeight
// (the veRAAC balance), as the CodeHawks recommendation asks. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57156-basegauge-users-can-claim-rewards-without-staking-codehawks.sol";

// Patch verification for finding 57156 (BaseGauge users can claim rewards without staking).
// The control (the unstaked ve holder takes the 1000 RWD on the original code) is the PoC's
// own test, test/57156-basegauge-users-can-claim-rewards-without-staking-codehawks_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57156PatchTest is Test {
    /// Same run, patched gauge: the ve holder with zero stake previews 0 RWD, so the run's
    /// require(owed == REWARD_AMOUNT, "preview") reverts and nothing leaves the gauge.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BaseGauge gauge = e.gauge();
        Token reward = e.rewardToken();
        Staker staker = e.staker();

        vm.expectRevert(bytes("preview"));
        e.run();

        // The run was rolled back: the gauge keeps its 1000 RWD, the ve holder got nothing.
        assertEq(reward.balanceOf(address(gauge)), 1000 ether, "gauge keeps the rewards");
        assertEq(reward.balanceOf(address(e)), 0, "ve holder unpaid");
        assertEq(e.claimed(), 0, "nothing claimed");

        // Rebuild the same state outside the reverted run: the staker stakes 1000 STK.
        staker.stakeInto(gauge, 1000 ether);
        assertEq(e.veToken().balanceOf(address(e)), 1000 ether, "ve holder still has 1000 veRAAC");
        assertEq(gauge.balances(address(e)), 0, "ve holder never staked");
        assertEq(gauge.earned(address(e)), 0, "zero stake earns 0");
        assertEq(gauge.earned(address(staker)), 1000 ether, "the accrual belongs to the staker");

        // The ve holder's claim pays 0; the staker's claim pays the full 1000 RWD.
        vm.prank(address(e));
        assertEq(gauge.getReward(), 0, "ve holder claim pays 0");
        assertEq(reward.balanceOf(address(e)), 0, "ve holder still unpaid");
        assertEq(staker.claim(gauge), 1000 ether, "staker claims 1000");
        assertEq(reward.balanceOf(address(staker)), 1000 ether, "staker holds 1000 RWD");
        assertEq(reward.balanceOf(address(gauge)), 0, "gauge paid out to the staker");
        console2.log("staker paid (RWD wei)", reward.balanceOf(address(staker)));
    }

    /// The patched gauge still pays stakers pro rata to their stake, and holding veRAAC on
    /// top of a stake neither adds to nor subtracts from the payout.
    function test_patched_stakersPaidProRata() public {
        Token stake = new Token("STK");
        Token reward = new Token("RWD");
        Token ve = new Token("veRAAC");
        BaseGauge gauge = new BaseGauge(stake, reward, ve);
        Staker a = new Staker(stake);
        Staker b = new Staker(stake);

        stake.mint(address(a), 750 ether);
        stake.mint(address(b), 250 ether);
        reward.mint(address(gauge), 1000 ether);
        ve.mint(address(a), 5000 ether); // a large ve balance must not change a's share

        a.stakeInto(gauge, 750 ether);
        b.stakeInto(gauge, 250 ether);
        assertEq(gauge.totalSupply(), 1000 ether, "total staked");
        assertEq(gauge.earned(address(a)), 750 ether, "a: 750/1000 of the accrual");
        assertEq(gauge.earned(address(b)), 250 ether, "b: 250/1000 of the accrual");

        assertEq(a.claim(gauge), 750 ether, "a claims 750");
        assertEq(b.claim(gauge), 250 ether, "b claims 250");
        assertEq(reward.balanceOf(address(a)), 750 ether, "a holds 750 RWD");
        assertEq(reward.balanceOf(address(b)), 250 ether, "b holds 250 RWD");
        assertEq(reward.balanceOf(address(gauge)), 0, "every accrued RWD paid to stakers");

        // Claims checkpoint the index: a second claim in the same block pays nothing.
        assertEq(a.claim(gauge), 0, "no double claim");
        assertEq(gauge.balances(address(a)), 750 ether, "stake untouched by claims");
    }
}
