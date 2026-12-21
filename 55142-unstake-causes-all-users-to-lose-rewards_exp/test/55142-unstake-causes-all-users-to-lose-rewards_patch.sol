// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched StakingVault: _unstake subtracts userShares[user][poolId] from the
// cycle total. The Exploit and its run() checks are otherwise the original file.
import "../patch/src/test/55142-unstake-causes-all-users-to-lose-rewards.sol";

// The control (the original code zeroes the cycle) is
// test/55142-unstake-causes-all-users-to-lose-rewards_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnstakeZerosRewardsPatchTest is Test {
    /// Same run, patched vault: the cycle total falls by 1000, not to 0, so
    /// run()'s check reverts and the stake is rolled back. Replayed without
    /// that check, the user's claim is 2000 * 1000 / 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakingVault vault = e.vault();
        MockStakingToken tok = e.stakingToken();
        Actor user = e.user();
        Actor attacker = e.attacker();

        vm.expectRevert(bytes("pool shares should be zeroed"));
        e.run();

        assertEq(e.sharesAfterUnstake(), 0, "run rolled back");
        assertEq(e.userRewardAfter(), 0, "no reward stored");
        assertEq(vault.totalShares(1, 1), 0, "no stake committed");
        assertEq(vault.owedRewards(address(user)), 0, "user owed stays 0");
        assertEq(vault.stakedAmount(address(user)), 0, "user principal not taken");
        assertEq(tok.balanceOf(address(user)), 0, "user mint rolled back");
        assertEq(tok.balanceOf(address(attacker)), 0, "attacker mint rolled back");

        tok.mint(address(user), 1000);
        tok.mint(address(attacker), 1000);
        user.approveAndStake(vault, tok, 1000);
        attacker.approveAndStake(vault, tok, 1000);
        assertEq(vault.totalShares(1, 1), 2000, "both staked");

        vault.injectRewards(1, 2000);
        attacker.unstake(vault);

        assertEq(vault.totalShares(1, 1), 1000, "only the attacker's 1000 removed");
        assertEq(vault.userShares(address(user), 1), 1000, "user shares remain");
        assertEq(vault.stakedAmount(address(attacker)), 0, "attacker exited");
        assertEq(tok.balanceOf(address(attacker)), 1000, "attacker principal returned");
        assertEq(tok.balanceOf(address(vault)), 1000, "user principal still in the vault");

        uint256 reward = vault.claimRewardsToOwed(address(user));
        assertEq(reward, 2000, "2000 units * 1000 / 1000 remaining shares");
        assertEq(vault.owedRewards(address(user)), 2000, "user is paid");

        console2.log("shares after unstake", vault.totalShares(1, 1));
        console2.log("user reward", reward);
    }

    /// Two stakers claim a 1000/1000 split, then one exit removes only that
    /// staker's shares and returns the principal. The other staker's owed
    /// reward stays 1000. The last exit brings the cycle total to 0.
    function test_patched_claimAndUnstakeKeepRemainingShares() public {
        MockStakingToken tok = new MockStakingToken();
        StakingVault vault = new StakingVault(tok);
        Actor alice = new Actor();
        Actor bob = new Actor();

        tok.mint(address(alice), 1000);
        tok.mint(address(bob), 1000);
        alice.approveAndStake(vault, tok, 1000);
        bob.approveAndStake(vault, tok, 1000);
        assertEq(vault.totalShares(1, 1), 2000, "both staked");

        vault.injectRewards(1, 2000);
        assertEq(vault.claimRewardsToOwed(address(alice)), 1000, "alice half");
        assertEq(vault.claimRewardsToOwed(address(bob)), 1000, "bob half");

        bob.unstake(vault);
        assertEq(vault.totalShares(1, 1), 1000, "alice's 1000 remain");
        assertEq(vault.userShares(address(alice), 1), 1000, "alice shares");
        assertEq(vault.userShares(address(bob), 1), 0, "bob shares cleared");
        assertEq(vault.owedRewards(address(alice)), 1000, "alice owed kept");
        assertEq(vault.stakedAmount(address(bob)), 0, "bob unstaked");
        assertEq(tok.balanceOf(address(bob)), 1000, "bob principal");
        assertEq(tok.balanceOf(address(vault)), 1000, "alice principal stays");

        alice.unstake(vault);
        assertEq(vault.totalShares(1, 1), 0, "last 1000 removed");
        assertEq(tok.balanceOf(address(alice)), 1000, "alice principal");
        assertEq(tok.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.owedRewards(address(alice)), 1000, "claimed reward kept");

        vm.expectRevert(bytes("nothing staked"));
        alice.unstake(vault);

        console2.log("alice owed", vault.owedRewards(address(alice)));
        console2.log("bob balance", tok.balanceOf(address(bob)));
    }
}
