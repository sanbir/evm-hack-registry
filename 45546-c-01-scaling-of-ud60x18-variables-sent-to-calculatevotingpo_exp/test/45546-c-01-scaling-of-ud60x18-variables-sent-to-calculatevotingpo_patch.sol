// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeGuan.getVotingPowerOf
// multiplies the curve factor, the remaining lock seconds and the stake by 1e18 before
// calling _calculateVotingPower, as Shieldify's C-01 recommendation asks. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {Exploit, StakeToken, RewardToken, VeGuan} from
    "../patch/src/test/45546-c-01-scaling-of-ud60x18-variables-sent-to-calculatevotingpo.sol";

// Patch verification for finding 45546 (veGUAN voting power ignores the lock duration).
// The control (the 1 second lock takes half the pot on the original code) is the PoC's own
// test, test/45546-c-01-scaling-of-ud60x18-variables-sent-to-calculatevotingpo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45546PatchTest is Test {
    uint256 internal constant UNIT = 1e18;
    address internal constant LONG = address(0x10C);

    /// Same run, patched veGUAN: the 28 day lock now outweighs the 1 second lock, so the
    /// exploit's check that both powers equal the stake fails and the claim is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.rewardToken();
        StakeToken stake = e.stakeToken();
        VeGuan ve = e.ve();

        vm.expectRevert(bytes("long"));
        e.run();

        // Nothing was paid: veGUAN keeps the whole 200 token pot, the attacker has none.
        assertEq(reward.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(reward.balanceOf(address(ve)), 200 ether, "pot intact");
        assertEq(stake.balanceOf(address(e)), 200 ether, "stakes rolled back");

        // The positions the exploit builds, valued by the patched function.
        vm.startPrank(address(e));
        stake.approve(address(ve), 200 ether);
        ve.stake(1, LONG, 100 ether, ve.MAX_LOCK());
        ve.stake(2, address(e), 100 ether, 1);
        vm.stopPrank();
        (, uint256 longVp) = ve.getVotingPowerOf(1);
        (, uint256 shortVp) = ve.getVotingPowerOf(2);
        assertEq(longVp, 100 ether * UNIT * (28 days + 1), "long: stake x (1 + 2419200 s)");
        assertEq(shortVp, 100 ether * UNIT * 2, "short: stake x (1 + 1 s)");

        // The short lock's claim is now a sliver of the pot, not half of it.
        vm.prank(address(e));
        uint256 paid = ve.claim(2);
        assertEq(paid, uint256(200 ether) * 2 / (28 days + 3), "short share = 2 / 2419203 of the pot");
        assertLt(paid, 1 ether / 1000, "under 0.001 token");
        console2.log("patched long power", longVp);
        console2.log("patched short power", shortVp);
        console2.log("patched short claim (wei)", paid);
    }

    /// The patched voting power still behaves as a ve-curve: it grows with the remaining lock,
    /// decays as time passes, falls back to the bare stake once unlocked, and the reward split
    /// pays the long lock almost the whole pot.
    function test_patched_votingPowerDecaysAndSplitsByLock() public {
        StakeToken stake = new StakeToken();
        RewardToken reward = new RewardToken();
        VeGuan ve = new VeGuan(stake, reward);
        reward.mint(address(ve), 200 ether);
        stake.mint(address(this), 200 ether);
        stake.approve(address(ve), 200 ether);
        ve.stake(1, LONG, 100 ether, ve.MAX_LOCK());
        ve.stake(2, address(this), 100 ether, 1);

        (uint256 sfLong, uint256 longVp) = ve.getVotingPowerOf(1);
        (uint256 sfShort, uint256 shortVp) = ve.getVotingPowerOf(2);
        assertEq(sfLong, (28 days + 1) * UNIT, "long multiplier 1 + 2419200");
        assertEq(sfShort, 2 * UNIT, "short multiplier 1 + 1");
        assertGt(longVp, shortVp, "longer lock, more power");

        // Half the lock elapses: the long lock's power decays; the short lock is unlocked.
        vm.warp(block.timestamp + 14 days);
        (, uint256 longHalf) = ve.getVotingPowerOf(1);
        (uint256 sfUnlocked, uint256 shortUnlocked) = ve.getVotingPowerOf(2);
        assertEq(longHalf, 100 ether * UNIT * (14 days + 1), "decayed with remaining time");
        assertLt(longHalf, longVp, "power decays");
        assertEq(sfUnlocked, UNIT, "unlocked multiplier is 1");
        assertEq(shortUnlocked, 100 ether * UNIT, "unlocked power is the stake (UD60x18)");

        // The long locker's claim takes almost the whole pot.
        vm.prank(LONG);
        uint256 paidLong = ve.claim(1);
        assertEq(paidLong, uint256(200 ether) * (14 days + 1) / (14 days + 2), "long share by lock");
        assertEq(reward.balanceOf(LONG), paidLong, "transferred");
        assertGt(paidLong, 199 ether, "long lock gets over 199 of 200");
    }
}
