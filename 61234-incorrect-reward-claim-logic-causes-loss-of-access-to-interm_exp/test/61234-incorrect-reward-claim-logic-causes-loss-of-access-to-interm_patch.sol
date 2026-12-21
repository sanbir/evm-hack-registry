// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewards.claimOperatorFee
// breaks on the first undistributed epoch and stores newLast, the claim-cursor fix
// Suzaku shipped in suzaku-core commit 6a0cbb1. Everything else is byte-for-byte the
// vulnerable file, including RewardsFixed and the Exploit.
import "../patch/src/test/61234-incorrect-reward-claim-logic-causes-loss-of-access-to-interm.sol";

// Patch verification for finding 61234 (claim cursor skips intermediate epochs).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61234-incorrect-reward-claim-logic-causes-loss-of-access-to-interm_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61234PatchTest is Test {
    /// Same sequence as Exploit.run(), patched Rewards: the first claim leaves the
    /// cursor at epoch 1, so epoch 2 is still paid and nothing is stranded.
    /// Exploit.run() itself reverts on its cursor assertion.
    function test_patched_exploitBlocked() public {
        Token reward = new Token();
        Middleware middleware = new Middleware();
        Rewards rewards = new Rewards(middleware);
        uint256 epoch1 = 100 ether;
        uint256 n = 1_000 ether;
        reward.mint(address(rewards), epoch1 + n);

        middleware.setEpoch(5);
        rewards.distributeRewards(1, address(this), epoch1, rewards.BPS());
        rewards.claimOperatorFee(address(reward), address(this));

        assertEq(rewards.lastEpochClaimedOperator(address(this), address(reward)), 1, "cursor stops at epoch 1");
        assertEq(reward.balanceOf(address(this)), epoch1, "first claim paid epoch 1");

        rewards.distributeRewards(2, address(this), n, rewards.BPS());
        middleware.setEpoch(9);
        rewards.claimOperatorFee(address(reward), address(this));

        assertEq(reward.balanceOf(address(this)), epoch1 + n, "epoch 2 was paid");
        assertEq(reward.balanceOf(address(rewards)), 0, "nothing stranded");
        assertEq(rewards.lastEpochClaimedOperator(address(this), address(reward)), 2, "cursor stops at epoch 2");

        Exploit e = new Exploit();
        vm.expectRevert(bytes("cursor jumped to current-1"));
        e.run();
    }

    /// Honest operator claims still pay every distributed epoch, including one
    /// distributed after an earlier claim, and a claim with nothing due still reverts.
    function test_patched_claimPaysLaterDistributedEpoch() public {
        Token reward = new Token();
        Middleware middleware = new Middleware();
        Rewards rewards = new Rewards(middleware);
        uint256 epoch1 = 100 ether;
        uint256 n = 1_000 ether;
        reward.mint(address(rewards), epoch1 + n);

        middleware.setEpoch(5);
        rewards.distributeRewards(1, address(this), epoch1, rewards.BPS());
        rewards.claimOperatorFee(address(reward), address(this));
        assertEq(reward.balanceOf(address(this)), epoch1, "honest first claim paid 100");
        assertEq(rewards.lastEpochClaimedOperator(address(this), address(reward)), 1, "cursor at paid epoch");

        rewards.distributeRewards(2, address(this), n, rewards.BPS());
        middleware.setEpoch(9);
        rewards.claimOperatorFee(address(reward), address(this));
        assertEq(reward.balanceOf(address(this)), epoch1 + n, "honest second claim paid 1000");
        assertEq(reward.balanceOf(address(rewards)), 0, "rewards contract emptied");

        vm.expectRevert(abi.encodeWithSelector(Rewards.NoRewardsToClaim.selector, address(this)));
        rewards.claimOperatorFee(address(reward), address(this));

        Token reward2 = new Token();
        Middleware middleware2 = new Middleware();
        Rewards rewards2 = new Rewards(middleware2);
        middleware2.setEpoch(5);
        vm.expectRevert(abi.encodeWithSelector(Rewards.NoRewardsToClaim.selector, address(this)));
        rewards2.claimOperatorFee(address(reward2), address(this));
    }
}
