// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Logic.depositRewards
// rejects a duration above 4 weeks, the maximum-duration fix Paladin shipped
// for finding 61557. Everything else is the vulnerable file, including
// LogicFixed, the Exploit and the attack it runs.
import "../patch/src/test/61557-reward-distribution-can-be-blocked-by-an-initial-distributio.sol";

// Patch verification for finding 61557 (a long first distribution blocks the next notify).
// The control (the second notify reverts and the staker is paid 0 on the original code)
// is the PoC's own test,
// test/61557-reward-distribution-can-be-blocked-by-an-initial-distributio_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61557PatchTest is Test {
    /// Same attack, patched Logic: the grief duration is above 4 weeks, so the first
    /// notify reverts and the pool never stores an end near uint32 max.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Logic logic = e.logic();
        Token reward = e.reward();
        Funder funder = e.funder();

        vm.expectRevert(bytes("duration"));
        e.run();

        // run() rolled back: nothing staked, notified, or paid.
        assertEq(logic.totalLiquidity(), 0, "no stake recorded");
        assertEq(logic.userLiquidity(address(e)), 0, "staker liquidity unchanged");
        (uint96 rate,, uint32 endTs) = logic.rewardData();
        assertEq(rate, 0, "ratePerSec not set");
        assertEq(endTs, 0, "endTimestamp not filled");
        assertEq(reward.balanceOf(address(logic)), 0, "logic holds no RWD");
        assertEq(reward.balanceOf(address(funder)), 0, "honest notifier never funded");
        assertEq(e.paid(), 0, "claim never ran");
        assertFalse(e.secondReverted(), "second notify never reached");
    }

    /// Honest 1-week and 4-week notifies still work, a second notify while the first
    /// is active is accepted, and the sole staker is paid the streamed rewards.
    /// A duration of 4 weeks plus one second is rejected.
    function test_patched_cappedNotifyAndClaimStillWork() public {
        Token reward = new Token("Reward", "RWD", 18);
        Logic logic = new Logic(reward);
        logic.stake(1 ether);

        uint256 firstAmount = 604800;
        reward.mint(address(this), firstAmount + 100 ether);
        reward.approve(address(logic), type(uint256).max);

        logic.depositRewards(firstAmount, 1 weeks);
        (uint96 rate,, uint32 endTs) = logic.rewardData();
        assertEq(rate, 1, "first rate");
        assertEq(endTs, uint32(logic.nowTs() + 1 weeks), "first end is one week out");

        logic.advance(3 days);
        logic.depositRewards(100 ether, 1 weeks);
        (rate,, endTs) = logic.rewardData();
        assertGt(rate, 1, "second notify raised the rate");
        assertEq(endTs, uint32(logic.nowTs() + 950400), "blended window is 950400 seconds");

        logic.advance(950400);
        uint256 paid = logic.claim();
        assertEq(paid, 99_999999999999792000, "staker paid the streamed rewards");
        assertGt(paid, 99 ether, "staker received the second distribution");

        // Fresh pool: 4 weeks is accepted, 4 weeks plus one second is not.
        Token reward2 = new Token("Reward", "RWD", 18);
        Logic logic2 = new Logic(reward2);
        logic2.stake(1 ether);
        reward2.mint(address(this), 4 weeks);
        reward2.approve(address(logic2), type(uint256).max);

        vm.expectRevert(bytes("duration"));
        logic2.depositRewards(1, 4 weeks + 1);

        logic2.depositRewards(4 weeks, 4 weeks);
        (rate,, endTs) = logic2.rewardData();
        assertEq(rate, 1, "4-week notify accepted");
        assertEq(endTs, uint32(logic2.nowTs() + 4 weeks), "4-week end stored");
    }
}
