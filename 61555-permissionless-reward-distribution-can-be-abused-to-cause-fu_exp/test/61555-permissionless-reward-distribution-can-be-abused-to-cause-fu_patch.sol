// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): depositRewards accepts
// only an allowlisted reward token, the fix Paladin shipped for finding 61555.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61555-permissionless-reward-distribution-can-be-abused-to-cause-fu.sol";

// Patch verification for finding 61555 (permissionless reward notify bricks the pool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61555-permissionless-reward-distribution-can-be-abused-to-cause-fu_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61555PatchTest is Test {
    /// Same attack, patched Logic: the max-rate notify reverts because the reward
    /// token is not allowlisted, so the staker's 1 LP is never locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token lp = e.lp();
        Logic logic = e.logic();
        Victim victim = e.victim();

        vm.expectRevert(bytes("allowlist"));
        e.run();

        // run() rolled back: nothing was minted, staked, or notified.
        assertEq(lp.balanceOf(address(logic)), 0, "logic holds no LP");
        assertEq(lp.balanceOf(address(victim)), 0, "staker LP unchanged");
        assertEq(logic.totalLiquidity(), 0, "no stake recorded");
        (, uint96 rate,,) = logic.rewardData();
        assertEq(rate, 0, "ratePerSec not set");
        assertFalse(logic.allowedRewardToken(address(e.reward())), "malicious token not allowlisted");
    }

    /// Honest stake, allowlisted notify, claim, and remove still work. An
    /// unallowlisted notify is rejected and does not stop the staker from exiting.
    function test_patched_stakeNotifyAndWithdrawStillWork() public {
        Token lp = new Token("Liquidity", "LP", 18);
        Token reward = new Token("Reward", "RWD", 18);
        Logic logic = new Logic(lp, reward);

        uint256 n = 1 ether;
        lp.mint(address(this), n);
        lp.approve(address(logic), n);
        logic.stake(n);
        assertEq(logic.userLiquidity(address(this)), n, "staked");
        assertEq(lp.balanceOf(address(logic)), n, "logic holds N");

        uint256 malicious = uint256(type(uint96).max) * 1 weeks;
        reward.mint(address(this), malicious);
        reward.approve(address(logic), malicious);
        vm.expectRevert(bytes("allowlist"));
        logic.depositRewards(malicious, 1 weeks);

        uint256 back = logic.removeLiquidity(n);
        assertEq(back, n, "unstake after rejected notify");
        assertEq(lp.balanceOf(address(this)), n, "staker received N");
        assertEq(lp.balanceOf(address(logic)), 0, "nothing locked");

        lp.approve(address(logic), n);
        logic.stake(n);

        vm.prank(logic.REWARD_ADMIN());
        logic.allowRewardToken(address(reward));
        assertTrue(logic.allowedRewardToken(address(reward)), "reward allowlisted");

        uint256 honestAmount = 1 ether * 1 weeks;
        logic.depositRewards(honestAmount, 1 weeks);
        (, uint96 rate,,) = logic.rewardData();
        assertEq(rate, 1 ether, "honest rate");

        logic.advance(2);
        logic.claim();
        uint256 withdrawn = logic.removeLiquidity(n);
        assertEq(withdrawn, n, "withdraw after honest notify");
        assertEq(lp.balanceOf(address(this)), n, "staker received N after rewards");
        assertEq(lp.balanceOf(address(logic)), 0, "logic empty after withdraw");
        assertEq(logic.totalLiquidity(), 0, "total liquidity cleared");
    }
}
