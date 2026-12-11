// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultRewarder._claimVaultRewards
// credits the vault's entire reward-token balance (balanceAfter) instead of
// balanceAfter - balancesBefore[i], as the audit recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35120-h-7-users-can-deny-the-vault-from-claiming-reward-tokens-she.sol";

// Patch verification for finding 35120 (a public getReward front-run zeroes the vault's claim).
// The control (the 1,000 AURA gets stuck on the original code) is the PoC's own test,
// test/35120-h-7-users-can-deny-the-vault-from-claiming-reward-tokens-she_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35120PatchTest is Test {
    address internal constant DEPOSITOR = 0x000000000000000000000000000000000000bEEF;

    /// Same run, patched vault: the claim after the front-run credits the 1,000 AURA, so
    /// the exploit's check that the claim credited 0 fails and the run is rolled back.
    /// Replaying the same front-run by hand, the depositor is paid the full 1,000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        AuraRewardPool pool = e.pool();
        VaultRewarder vault = e.vault();

        vm.expectRevert(bytes("claim credited 0"));
        e.run();

        // The run was rolled back: the pool still owes the vault, nothing is stuck.
        assertEq(pool.earned(address(vault)), 1000e18, "pool still owes 1000");
        assertEq(reward.balanceOf(address(vault)), 0, "nothing parked in the vault");

        // The same front-run, step by step, against the patched vault.
        pool.getReward(address(vault), true);
        assertEq(reward.balanceOf(address(vault)), 1000e18, "front-run delivered 1000");

        vault.claimVaultRewards();
        assertEq(vault.accountedReward(0), 1000e18, "front-run tokens are credited");

        vault.payDepositors(DEPOSITOR);
        assertEq(reward.balanceOf(DEPOSITOR), 1000e18, "depositor paid 1000");
        assertEq(reward.balanceOf(address(vault)), 0, "nothing stuck in the vault");
        console2.log("patched: accounted after front-run, depositor paid");
        console2.log(reward.balanceOf(DEPOSITOR));
    }

    /// Honest flow: no front-run. The vault's own claim pulls the reward, credits it once,
    /// and payDepositors sends it out.
    function test_patched_honestClaimPaysDepositors() public {
        (RewardToken reward, AuraRewardPool pool, VaultRewarder vault) = _deploy(1000e18);

        vault.claimVaultRewards();
        assertEq(vault.accountedReward(0), 1000e18, "claim credits 1000");
        assertEq(pool.earned(address(vault)), 0, "pool paid out");

        vault.payDepositors(DEPOSITOR);
        assertEq(vault.paidOut(), 1000e18, "paidOut");
        assertEq(reward.balanceOf(DEPOSITOR), 1000e18, "depositor paid 1000");
        assertEq(reward.balanceOf(address(vault)), 0, "vault emptied");
    }

    /// Crediting the whole balance does not double count: a repeated claim before the
    /// payout keeps the credit at what the vault holds, and after a payout only newly
    /// arrived rewards are credited.
    function test_patched_repeatedClaimsDoNotDoubleCount() public {
        (RewardToken reward, AuraRewardPool pool, VaultRewarder vault) = _deploy(1000e18);

        vault.claimVaultRewards();
        vault.claimVaultRewards();
        assertEq(vault.accountedReward(0), 1000e18, "second claim does not add 1000 again");

        vault.payDepositors(DEPOSITOR);
        assertEq(reward.balanceOf(DEPOSITOR), 1000e18, "paid once");

        vault.claimVaultRewards();
        assertEq(vault.accountedReward(0), 0, "nothing new, nothing credited");

        reward.mint(address(pool), 500e18);
        pool.setEarned(address(vault), 500e18);
        vault.claimVaultRewards();
        assertEq(vault.accountedReward(0), 500e18, "only the new 500 is credited");

        vault.payDepositors(DEPOSITOR);
        assertEq(reward.balanceOf(DEPOSITOR), 1500e18, "depositor got 1000 + 500");
        assertEq(reward.balanceOf(address(vault)), 0, "vault emptied");
    }

    function _deploy(uint256 earned)
        internal
        returns (RewardToken reward, AuraRewardPool pool, VaultRewarder vault)
    {
        reward = new RewardToken();
        pool = new AuraRewardPool(reward);
        vault = new VaultRewarder(address(reward), address(pool), 1000e18);
        reward.mint(address(pool), earned);
        pool.setEarned(address(vault), earned);
    }
}
