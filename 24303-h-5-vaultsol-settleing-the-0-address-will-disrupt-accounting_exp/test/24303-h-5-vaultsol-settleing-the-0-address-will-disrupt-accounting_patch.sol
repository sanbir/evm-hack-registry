// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): settle(address(0))
// still runs the global loop, then returns before processLocal, and _saveContext
// writes the global account last. That is perennial-v2#86. Everything else is
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting.sol";

// Patch verification for Sherlock 2023-07 H-5 (AuditVault 24303).
// The control (the zero-address settle inflates global assets on the original
// code) is the PoC's own test,
// test/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract Finding24303PatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    /// Same run, patched vault. The second redemption pays 600, not 590, so the
    /// exploit's short-pay check reverts and the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("exit claims"));
        e.run();

        assertEq(e.assetsAfterZeroSettle(), 0, "run rolled back");
        assertEq(e.lockedAssets(), 0, "locked witness");
        assertEq(e.asset().balanceOf(ALICE), 0, "alice unminted");
        assertEq(e.asset().balanceOf(BOB), 0, "bob unminted");
        assertEq(e.asset().balanceOf(address(e.vault())), 0, "nothing locked");
        assertEq(e.vault().globalAssets(), 0, "no phantom claimable");
        assertEq(e.asset().balanceOf(e.vault().KEEPER()), 0, "keeper unpaid");
        console2.log("patched run reverted; vault balance");
        console2.log(e.asset().balanceOf(address(e.vault())));
    }

    /// Honest exit after settle(address(0)). The full keeper fee stays on the
    /// global account, and Alice and Bob are paid 980 each.
    function test_patched_zeroSettlePaysDepositorsInFull() public {
        Asset asset = new Asset();
        Vault vault = new Vault(address(asset));
        asset.mint(ALICE, 1000);
        asset.mint(BOB, 1000);
        vault.seed(ALICE, 1000);
        vault.seed(BOB, 1000);

        vault.advance();
        vault.redeem(ALICE, 400);
        vault.redeem(BOB, 400);
        vault.markSettled(40);
        vault.settle(address(0));
        assertEq(vault.globalAssets(), 760, "full keeper fee stays deducted");
        assertEq(vault.globalShares(), 1200, "shares unchanged");

        vault.settle(ALICE);
        vault.settle(BOB);
        assertEq(vault.assetsOf(ALICE), 380, "alice local claim");
        assertEq(vault.assetsOf(BOB), 380, "bob local claim");
        vault.claim(ALICE, 380);
        vault.claim(BOB, 380);
        assertEq(vault.globalAssets(), 0, "no phantom claimable");

        vault.advance();
        vault.redeem(ALICE, 600);
        vault.redeem(BOB, 600);
        vault.markSettled(0);
        vault.settle(ALICE);
        vault.settle(BOB);
        assertEq(vault.assetsOf(ALICE), 600, "alice exits at par");
        assertEq(vault.assetsOf(BOB), 600, "bob exits at par");
        vault.claim(ALICE, 600);
        vault.claim(BOB, 600);

        assertEq(asset.balanceOf(ALICE), 980, "alice received 1000 minus her 20 keeper");
        assertEq(asset.balanceOf(BOB), 980, "bob received 1000 minus his 20 keeper");
        assertEq(asset.balanceOf(address(vault)), 0, "nothing locked");
        assertEq(asset.balanceOf(vault.KEEPER()), 40, "same keeper fee");
        assertEq(vault.globalAssets(), 0, "global claimable cleared");
        console2.log("alice");
        console2.log(asset.balanceOf(ALICE));
        console2.log("bob");
        console2.log(asset.balanceOf(BOB));
        console2.log("vault");
        console2.log(asset.balanceOf(address(vault)));
    }
}
