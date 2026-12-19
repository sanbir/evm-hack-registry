// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: withdrawKerosene claims staking rewards before it zeros XP.
// The Exploit and run() are unchanged.
import "../patch/src/test/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof.sol";

// The control is test/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof_exp.sol
// on the original contracts. This file cannot import both copies.
contract Finding41693PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(address(e.dyadXP().staking()), address(e.staking()), "staking registered");
        assertEq(e.dyadXP().balanceOfNote(1), 1000e18, "setup xp");

        vm.expectRevert(bytes("user received 0"));
        e.run();

        assertEq(e.dyadXP().balanceOfNote(1), 1000e18, "xp unchanged");
        (, uint256 lastRewardTime, bool isStaked) = e.staking().stakes(1);
        assertEq(lastRewardTime, 0, "reward window still open");
        assertTrue(isStaked, "note still staked");
        RewardToken reward = e.reward();
        RewardHolder holder = e.holder();
        UniswapV3Staking staking = e.staking();
        assertEq(reward.balanceOf(address(holder)), 0, "holder still empty");
        assertEq(reward.balanceOf(address(e)), 1000e18, "seed still on the staker");

        vm.prank(address(e));
        reward.transfer(address(holder), 1000e18);
        holder.approve(reward, address(staking), 1000e18);
        vm.prank(address(e));
        assertEq(staking.claimRewards(1), 1000e18, "honest claim still pays 1000");
        assertEq(reward.balanceOf(address(e)), 1000e18, "staker received the 1000");
        assertEq(reward.balanceOf(address(holder)), 0, "holder paid the claim");
        assertEq(e.dyadXP().balanceOfNote(1), 1000e18, "claim does not change xp");
    }

    function test_patched_withdrawClaimsAccruedRewards() public {
        RewardToken reward = new RewardToken();
        DyadXP xp = new DyadXP();
        RewardHolder holder = new RewardHolder();
        UniswapV3Staking staking = new UniswapV3Staking(xp, reward, address(holder), 1);
        assertEq(address(xp.staking()), address(staking), "staking registered");

        xp.setNote(2, 7e18);
        xp.withdrawKerosene(2);
        assertEq(xp.balanceOfNote(2), 0, "unstaked withdraw still zeros");

        xp.setNote(1, 1000e18);
        staking.stake(1, 1, 0);
        reward.mint(address(holder), 2500e18);
        holder.approve(reward, address(staking), type(uint256).max);

        xp.withdrawKerosene(1);
        assertEq(reward.balanceOf(address(this)), 1000e18, "old window paid 1000");
        assertEq(xp.balanceOfNote(1), 0, "xp zeroed after the claim");
        assertEq(reward.balanceOf(address(holder)), 1500e18, "holder kept the unaccrued 1500");
        (, uint256 lastRewardTime,) = staking.stakes(1);
        assertEq(lastRewardTime, block.timestamp, "window closed at the withdraw");

        xp.setNote(1, 500e18);
        vm.warp(block.timestamp + 3);
        assertEq(staking.claimRewards(1), 1500e18, "next window priced at 500e18 XP");
        assertEq(reward.balanceOf(address(this)), 2500e18, "both windows paid");
        assertEq(reward.balanceOf(address(holder)), 0, "holder paid both windows");
    }

    function test_patched_directClaimStillPays() public {
        RewardToken reward = new RewardToken();
        DyadXP xp = new DyadXP();
        RewardHolder holder = new RewardHolder();
        UniswapV3Staking staking = new UniswapV3Staking(xp, reward, address(holder), 1);
        xp.setNote(1, 1000e18);
        staking.stake(1, 1, 0);
        reward.mint(address(holder), 1000e18);
        holder.approve(reward, address(staking), 1000e18);

        assertEq(staking.claimRewards(1), 1000e18, "direct claim pays 1000");
        xp.withdrawKerosene(1);
        assertEq(reward.balanceOf(address(this)), 1000e18, "withdraw adds nothing after a claim");
        assertEq(xp.balanceOfNote(1), 0, "xp zeroed");
        assertEq(reward.balanceOf(address(holder)), 0, "holder empty");
    }
}
