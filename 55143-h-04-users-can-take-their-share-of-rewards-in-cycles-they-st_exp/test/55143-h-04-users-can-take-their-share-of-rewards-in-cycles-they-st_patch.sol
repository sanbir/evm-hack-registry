// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched StakingVault: closeCycle freezes the caller's share of the open cycle
// and claimRewardsToOwed pays that snapshot. The Exploit below is the original run.
import "../patch/src/test/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st.sol";

// The control (the original code pays 1000) is the PoC's own test,
// test/55143-h-04-users-can-take-their-share-of-rewards-in-cycles-they-st_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract Finding55143PatchTest is Test {
    /// Same Exploit.run(). The claim pays the unstake snapshot (0), so the run's
    /// require that it received 1000 reverts and no balance changes.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.rewardsToken();
        StakingVault vault = e.vault();

        vm.expectRevert(bytes("did not take 1000"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "attacker balance unchanged");
        assertEq(token.balanceOf(address(vault)), 0, "vault balance unchanged");
        assertEq(vault._rewardPoolRewards(1, 2), 0, "cycle 2 unchanged");
        assertEq(vault.currentCycleId(), 1, "cycle index unchanged");

        // Same sequence on the patched vault, without the run's require.
        vault.stake(100);
        vault.endCycleIfNeeded();
        vault.unstake();
        vault.acceptPositionManagerRewards(1000);
        vault.endCycleIfNeeded();
        uint256 paid = vault.claimRewardsToOwed();

        assertEq(paid, 0, "snapshot at unstake is 0");
        assertEq(token.balanceOf(address(this)), 0, "caller received nothing");
        assertEq(vault._rewardPoolRewards(1, 2), 1000, "the 1000 stays in the cycle");
        assertEq(token.balanceOf(address(vault)), 1000, "vault holds the 1000");
        console2.log("patched paid", paid);
        console2.log("cycle 2 left", vault._rewardPoolRewards(1, 2));
    }

    /// Rewards accepted while the user was staked are paid. A deposit after unstake is not.
    function test_patched_accruedShareIsPaidAndLaterDepositsStay() public {
        RewardToken token = new RewardToken();
        StakingVault vault = new StakingVault(token);

        vault.stake(100);
        vault.acceptPositionManagerRewards(250);
        vault.endCycleIfNeeded();
        vault.acceptPositionManagerRewards(400);
        vault.unstake();
        vault.acceptPositionManagerRewards(1000);
        vault.endCycleIfNeeded();

        uint256 paid = vault.claimRewardsToOwed();
        assertEq(paid, 650, "250 from cycle 1 + 400 frozen from cycle 2");
        assertEq(token.balanceOf(address(this)), 650, "staker paid 650");
        assertEq(vault._rewardPoolRewards(1, 1), 0, "cycle 1 settled");
        assertEq(vault._rewardPoolRewards(1, 2), 1000, "post-unstake 1000 stays");
        assertEq(token.balanceOf(address(vault)), 1000, "vault holds the 1000");
        console2.log("honest paid", paid);
        console2.log("cycle 2 left", vault._rewardPoolRewards(1, 2));
    }

    /// Two stakers. The one who leaves takes only the share frozen at unstake.
    /// Rewards accepted after that go to the staker who was still in the cycle.
    function test_patched_twoStakersKeepTheirOwnAccrual() public {
        RewardToken token = new RewardToken();
        StakingVault vault = new StakingVault(token);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        vm.prank(alice);
        vault.stake(100);
        vm.prank(bob);
        vault.stake(100);
        vault.acceptPositionManagerRewards(1000);

        vm.prank(alice);
        vault.unstake();
        vault.acceptPositionManagerRewards(400);

        vault.endCycleIfNeeded();
        vm.prank(bob);
        vault.unstake();
        vault.endCycleIfNeeded();

        vm.prank(alice);
        uint256 alicePaid = vault.claimRewardsToOwed();
        vm.prank(bob);
        uint256 bobPaid = vault.claimRewardsToOwed();

        assertEq(alicePaid, 500, "alice frozen half of the 1000");
        assertEq(bobPaid, 900, "bob 500 plus the 400 accepted after alice left");
        assertEq(token.balanceOf(alice), 500, "alice balance");
        assertEq(token.balanceOf(bob), 900, "bob balance");
        assertEq(token.balanceOf(address(vault)), 0, "vault paid out");
        assertEq(vault._rewardPoolRewards(1, 1), 0, "cycle 1 settled");
        console2.log("alice", alicePaid);
        console2.log("bob", bobPaid);
    }
}
