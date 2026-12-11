// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ElyVault.price subtracts the
// 18-decimal fee without scaling it by 1e18 again, as the Pashov recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import {
    Asset,
    ElyVault,
    ElyVaultFixed,
    Exploit
} from "../patch/src/test/63545-h-02-elyasset-price-calculation-errors-cause-underflow-rever.sol";

// Patch verification for finding 63545 (Elytra H-02, elyAsset price underflow).
// The control (redeem reverts and 1,050 ASSET stays stuck on the original code) is the
// PoC's own test, test/63545-h-02-elyasset-price-calculation-errors-cause-underflow-rever_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63545PatchTest is Test {
    /// Same run, patched vault: price() no longer underflows, the redeem pays out, so the
    /// exploit's check that the redeem reverted fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        ElyVault vault = e.vault();

        vm.expectRevert(bytes("reverted"));
        e.run();

        // Rolled back: nothing was left stuck in the vault.
        assertEq(asset.balanceOf(address(vault)), 0, "nothing stuck");
        assertEq(asset.balanceOf(address(e)), 0, "holder untouched");

        // The same position the exploit builds now redeems at the fair price.
        asset.mint(address(vault), 1050 ether);
        vault.mintShares(address(e), 1000 ether);
        assertEq(vault.price(), 1.045 ether, "price = (1050 - 5) / 1000");
        uint256 payout = vault.redeem(address(e));

        assertEq(payout, 1045 ether, "pays 1045");
        assertEq(asset.balanceOf(address(e)), 1045 ether, "holder received 1045");
        assertEq(asset.balanceOf(address(vault)), 5 ether, "only the 5 ASSET fee stays");
        assertEq(vault.shares(address(e)), 0, "shares burned");
        console2.log("patched payout");
        console2.log(payout);
    }

    /// Honest holders split the vault pro rata at the patched price, which equals the
    /// reference (fixed) formula; the fee stays in the vault.
    function test_patched_redeemPaysProRata() public {
        Asset asset = new Asset();
        ElyVault vault = new ElyVault(asset);
        ElyVaultFixed ref = new ElyVaultFixed(asset);
        assertEq(vault.price(), ref.price(), "same as the reference formula");

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        asset.mint(address(vault), 1050 ether);
        vault.mintShares(alice, 600 ether);
        vault.mintShares(bob, 400 ether);

        assertEq(vault.redeem(alice), 627 ether, "600 shares * 1.045");
        assertEq(vault.redeem(bob), 418 ether, "400 shares * 1.045");
        assertEq(asset.balanceOf(alice), 627 ether, "alice");
        assertEq(asset.balanceOf(bob), 418 ether, "bob");
        assertEq(asset.balanceOf(address(vault)), 5 ether, "fee remains");
        assertEq(vault.shares(alice) + vault.shares(bob), 0, "shares burned");
    }
}
