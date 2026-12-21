// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewards scales each
// vault by operatorClassShares for that vault's asset class, as Suzaku shipped
// in commit f9bfdf7. Everything else is byte-for-byte the vulnerable file,
// including RewardsFixed and Exploit.
import "../patch/src/test/61237-vault-rewards-incorrectly-scaled-by-cross-asset-class-operat.sol";

// Patch verification for finding 61237 (vault rewards scaled by the cross-asset
// operator total). The control (the dilution happens on the original code) is
// the PoC's own test, test/61237-vault-rewards-incorrectly-scaled-by-cross-asset-class-operat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61237PatchTest is Test {
    /// Same run, patched Rewards: vault 2 is stored at 2000 bp, so the exploit's
    /// 1700 bp check reverts and the 17,000 / 3,000 split never lands.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai token = e.token();
        Rewards rewards = e.rewards();

        vm.expectRevert(bytes("vault2 share"));
        e.run();

        // run() rolled back: nothing minted, nothing paid, nothing reclaimed.
        assertEq(token.balanceOf(rewards.staker()), 0, "staker not paid the short 17000");
        assertEq(token.balanceOf(rewards.reclaimer()), 0, "3000 not reclaimed");
        assertEq(token.balanceOf(address(rewards)), 0, "rewards holds no leftover");
        assertEq(rewards.vaultShares(1, rewards.vault2()), 0, "run did not record the buggy 1700");
        assertEq(rewards.paid(), 0, "paid rolled back with the revert");
        assertEq(rewards.undistributed(), 0, "undistributed rolled back");

        console2.log("staker after blocked run", token.balanceOf(rewards.staker()));
        console2.log("reclaimer after blocked run", token.balanceOf(rewards.reclaimer()));
    }

    /// Honest distribute of the same epoch: vault 2 and vault 3 keep their own
    /// class shares, the staker is paid the fair 20,000, and nothing is reclaimed.
    function test_patched_distributePaysAssetClassShare() public {
        Dai token = new Dai();
        Middleware middleware = new Middleware();
        VaultManager vaultManager = new VaultManager();
        Rewards rewards = new Rewards(token, middleware, vaultManager);

        middleware.setAssetClasses(1, 2, 3);
        rewards.setRewardsShareForAssetClass(1, 5000);
        rewards.setRewardsShareForAssetClass(2, 2000);
        rewards.setRewardsShareForAssetClass(3, 3000);
        middleware.setTotalStake(1, 1, 1000);
        middleware.setTotalStake(1, 2, 100);
        middleware.setTotalStake(1, 3, 100);
        middleware.setOperatorStake(1, rewards.operatorB(), 1, 700);
        middleware.setOperatorStake(1, rewards.operatorB(), 2, 100);
        middleware.setOperatorStake(1, rewards.operatorB(), 3, 100);
        vaultManager.setVaultAssetClass(rewards.vault2(), 2);
        vaultManager.setVaultAssetClass(rewards.vault3(), 3);
        rewards.setVaultStake(rewards.vault2(), 100);
        rewards.setVaultStake(rewards.vault3(), 100);
        token.mint(address(rewards), rewards.EPOCH_REWARDS());

        rewards.distribute(1, rewards.operatorB());

        assertEq(rewards.operatorBeneficiariesShares(1, rewards.operatorB()), 8500, "cross-asset total still 8500");
        assertEq(rewards.operatorClassShares(1, rewards.operatorB(), 2), 2000, "class 2 share 2000 bp");
        assertEq(rewards.operatorClassShares(1, rewards.operatorB(), 3), 3000, "class 3 share 3000 bp");
        assertEq(rewards.vaultShares(1, rewards.vault2()), 2000, "vault2 paid the class-2 share");
        assertEq(rewards.vaultShares(1, rewards.vault3()), 3000, "vault3 paid the class-3 share");
        assertEq(rewards.paid(), 20_000e18, "vault2 paid the fair 20000");
        assertEq(rewards.fairPaid(), 20_000e18, "fair");
        assertEq(rewards.undistributed(), 0, "nothing reclaimed");
        assertEq(token.balanceOf(rewards.staker()), 20_000e18, "staker receives 20000");
        assertEq(token.balanceOf(rewards.reclaimer()), 0, "reclaimer empty");
        assertEq(token.balanceOf(address(rewards)), 80_000e18, "other class rewards stay in Rewards");

        console2.log("vault2 share bp", rewards.vaultShares(1, rewards.vault2()));
        console2.log("staker paid", token.balanceOf(rewards.staker()));
        console2.log("reclaimed", token.balanceOf(rewards.reclaimer()));
    }
}
