// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MyStaking.stake() stores
// claimableAmount() into unclaimedAmount instead of adding it on top, because
// claimableAmount() already includes unclaimedAmount. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin.sol";

// Patch verification for AuditVault finding 57532 (Magic Yearn MyStaking.stake).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin_exp.sol.
//
// Run offline: cd 57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin_exp && forge test --offline -vv
contract Finding57532PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched stake(): the second stake(0) leaves the stored reward at
    /// 1,000 RWD, so the run's own check that it doubled reverts and nothing is taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken reward = e.reward();
        MyStaking staking = e.staking();

        vm.expectRevert(bytes("doubled"));
        e.run();

        // The whole run is rolled back: no reward was moved to the sink or paid out.
        assertEq(reward.balanceOf(SINK), 0, "sink holds no RWD");
        assertEq(e.attackerPaid(), 0, "attacker paid nothing");
        assertEq(staking.paid(address(e)), 0, "no payout booked for the attacker");
        assertEq(staking.paid(address(e.victim())), 0, "no payout booked for the victim");
    }

    /// The attack's steps one by one on the patched code: repeated stake(0) calls keep
    /// the stored reward at 1,000 RWD and each equal staker claims exactly half the pool.
    function test_patched_repeatedStakeKeepsFairShare() public {
        MiniToken stakeToken = new MiniToken("Stake", "STK");
        MiniToken reward = new MiniToken("Reward", "RWD");
        MyStaking staking = new MyStaking(stakeToken, reward);
        VictimStaker other = new VictimStaker();

        stakeToken.mint(address(this), 100 ether);
        stakeToken.mint(address(other), 100 ether);
        stakeToken.approve(address(staking), type(uint256).max);
        staking.stake(100 ether);
        other.approveAndStake(stakeToken, staking, 100 ether);

        reward.mint(address(this), 2000 ether);
        reward.approve(address(staking), type(uint256).max);
        staking.addReward(2000 ether);
        assertEq(staking.claimableAmount(address(this)), 1000 ether, "fair accrual");

        staking.stake(0);
        assertEq(_unclaimed(staking, address(this)), 1000 ether, "first store");
        staking.stake(0);
        assertEq(_unclaimed(staking, address(this)), 1000 ether, "second store does not double");
        assertEq(staking.claimableAmount(address(this)), 1000 ether, "claimable unchanged");

        staking.claim();
        other.claim(staking);
        assertEq(staking.paid(address(this)), 1000 ether, "staker A gets half");
        assertEq(staking.paid(address(other)), 1000 ether, "staker B gets half");
        assertEq(reward.balanceOf(address(staking)), 0, "pool fully and fairly distributed");
    }

    /// Topping up a position keeps earned rewards and later accrual is counted on the
    /// new size: 1,000 RWD earned on 100 STK, then 100 more STK, then another 2,000 RWD
    /// split 2:1 (200 vs 100 STK) pays this staker 1,000 + 1,333.33 RWD.
    function test_patched_topUpKeepsEarnedRewards() public {
        MiniToken stakeToken = new MiniToken("Stake", "STK");
        MiniToken reward = new MiniToken("Reward", "RWD");
        MyStaking staking = new MyStaking(stakeToken, reward);
        VictimStaker other = new VictimStaker();

        stakeToken.mint(address(this), 200 ether);
        stakeToken.mint(address(other), 100 ether);
        stakeToken.approve(address(staking), type(uint256).max);
        staking.stake(100 ether);
        other.approveAndStake(stakeToken, staking, 100 ether);

        reward.mint(address(this), 4000 ether);
        reward.approve(address(staking), type(uint256).max);
        staking.addReward(2000 ether);

        staking.stake(100 ether);
        assertEq(_unclaimed(staking, address(this)), 1000 ether, "earned reward stored once");
        assertEq(staking.totalStaked(), 300 ether, "stake added");

        staking.addReward(2000 ether);
        uint256 perShare = uint256(2000 ether) * 1e18 / 300 ether; // integer, as addReward computes it
        uint256 expectedSecond = 200 ether * perShare / 1e18;
        assertEq(staking.claimableAmount(address(this)), 1000 ether + expectedSecond, "claimable");

        staking.claim();
        other.claim(staking);
        assertEq(staking.paid(address(this)), 1000 ether + expectedSecond, "this staker paid");
        uint256 otherExpected = 1000 ether + 100 ether * perShare / 1e18;
        assertEq(staking.paid(address(other)), otherExpected, "other staker paid");
        assertLe(staking.paid(address(this)) + staking.paid(address(other)), 4000 ether, "never more than funded");
    }

    function _unclaimed(MyStaking staking, address user) internal view returns (uint256 amount) {
        (, amount,) = staking.userInfo(user);
    }
}
