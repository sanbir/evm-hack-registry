// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BobStaking.stake() rejects a
// different lockPeriod whenever the receiver already has a stake (also when the stored
// lockPeriod is 0), and a top-up restarts unlockTimestamp, as Pashov's H-01 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed.sol";

// Patch verification for finding 63719 (BOB Staking: bonus without locking).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63719-h-01-bonuses-obtainable-without-proper-locking-due-to-flawed_exp.sol.
//
// Run offline: forge test --offline -vv
contract BobFreeBonusPatchTest is Test {
    uint80 constant LONG_LOCK = uint80(21 * 30 days);

    address user = makeAddr("user");
    address rewardOwner = makeAddr("rewardOwner");

    MockERC20 token;
    BobStaking staking;
    BonusWrapper wrapper;

    function setUp() public {
        token = new MockERC20("BOB", "BOB");
        staking = new BobStaking(token);
        wrapper = new BonusWrapper(token, staking, rewardOwner);

        token.mint(user, 10_000e18);
        token.mint(rewardOwner, 10_000e18);
        vm.prank(user);
        token.approve(address(wrapper), type(uint256).max);
        vm.prank(rewardOwner);
        token.approve(address(wrapper), type(uint256).max);
    }

    /// Same attack, patched BobStaking: the second (long-lock) stake reverts with
    /// InconsistentLockPeriod, so no bonus is paid and run() unwinds completely.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 t = exploit.token();
        BobStaking s = exploit.staking();

        vm.expectRevert(bytes("InconsistentLockPeriod"));
        exploit.run();

        (uint256 amountStaked, uint80 lockPeriod, uint80 unlockTs) = s.stakers(address(exploit));
        assertEq(amountStaked, 0, "nothing staked");
        assertEq(lockPeriod, 0, "no lock recorded");
        assertEq(unlockTs, 0, "no unlock recorded");
        assertEq(t.balanceOf(address(s)), 0, "staking holds no bonus");
        assertEq(exploit.bonusStolen(), 0, "no bonus taken");
        assertEq(exploit.stakedAmount(), 0, "no stake booked");
    }

    /// The same two steps with a separate reward owner: the lockPeriod=0 stake still works,
    /// the long-lock top-up reverts and the reward owner keeps its whole bonus pool.
    function test_patched_lockSwitchRevertsAndRewardPoolKept() public {
        vm.prank(user);
        wrapper.stake(400e18, user, 0);

        vm.prank(user);
        vm.expectRevert(bytes("InconsistentLockPeriod"));
        wrapper.stake(400e18, user, LONG_LOCK);

        (uint256 amountStaked, uint80 lockPeriod,) = staking.stakers(user);
        assertEq(amountStaked, 400e18, "only the unlocked 400 staked");
        assertEq(lockPeriod, 0, "lock period unchanged");
        assertEq(token.balanceOf(rewardOwner), 10_000e18, "reward owner pays no bonus");
        assertEq(token.balanceOf(user), 9_600e18, "user keeps the second 400");
    }

    /// Honest flow: a first stake with the long lock gets the 200% bonus and is really locked.
    function test_patched_longLockStakeGetsBonusAndLocks() public {
        vm.prank(user);
        wrapper.stake(400e18, user, LONG_LOCK);

        (uint256 amountStaked, uint80 lockPeriod, uint80 unlockTs) = staking.stakers(user);
        assertEq(amountStaked, 1_200e18, "400 + 800 bonus staked");
        assertEq(lockPeriod, LONG_LOCK, "long lock recorded");
        assertEq(unlockTs, uint80(block.timestamp) + LONG_LOCK, "unlock in 21 months");
        assertTrue(staking.isLocked(user), "locked");
        assertEq(token.balanceOf(rewardOwner), 9_200e18, "bonus paid once");
    }

    /// Honest top-ups with the same lock period still work; a top-up after the old lock expired
    /// re-locks the whole position for a full period (the dust-then-large timing variant).
    function test_patched_sameLockTopUpsWorkAndReLock() public {
        // lockPeriod 0 staker can keep adding with lockPeriod 0, no bonus
        address flex = makeAddr("flex");
        token.mint(flex, 1_000e18);
        vm.startPrank(flex);
        token.approve(address(wrapper), type(uint256).max);
        wrapper.stake(100e18, flex, 0);
        wrapper.stake(100e18, flex, 0);
        vm.stopPrank();
        (uint256 flexStaked,,) = staking.stakers(flex);
        assertEq(flexStaked, 200e18, "flexible top-up works");
        assertFalse(staking.isLocked(flex), "flexible stays unlocked");

        // long-lock dust stake, wait until it expires, then a large top-up
        vm.prank(user);
        wrapper.stake(1e18, user, LONG_LOCK);
        vm.warp(block.timestamp + LONG_LOCK + 1);
        assertFalse(staking.isLocked(user), "dust lock expired");

        vm.prank(user);
        wrapper.stake(1_000e18, user, LONG_LOCK);
        (uint256 amountStaked,, uint80 unlockTs) = staking.stakers(user);
        assertEq(amountStaked, 3e18 + 3_000e18, "both stakes plus bonuses");
        assertEq(unlockTs, uint80(block.timestamp) + LONG_LOCK, "top-up restarts the lock");
        assertTrue(staking.isLocked(user), "bonus-earning top-up is locked");
    }
}
