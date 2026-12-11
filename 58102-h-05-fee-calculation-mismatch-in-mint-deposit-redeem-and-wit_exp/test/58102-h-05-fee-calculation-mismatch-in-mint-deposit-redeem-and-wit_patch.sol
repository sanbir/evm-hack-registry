// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): As4626.previewDeposit and
// As4626.previewRedeem take the fee as amount * BP / (BP + FEE) (Astrolab's revSubBp)
// instead of amount * (BP - FEE) / BP (subBp). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit.sol";

// Patch verification for finding 58102 (Astrolab As4626, deposit and redeem charge the
// fee on the gross amount). The control (the overcharge happens on the original code) is
// the PoC's own test, test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58102PatchTest is Test {
    /// Same run, patched vault: deposit(110) mints the fair 100 shares, so the run's
    /// check that it got the short 99 fails and the whole run is rolled back. Replaying
    /// the same two steps on the same state shows neither side is short any more.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        As4626 vault = e.vault();
        Depositor depositor = e.depositor();

        vm.expectRevert(bytes("deposit mints 99"));
        e.run();

        // Rolled back: nothing deposited or redeemed.
        assertEq(vault.balanceOf(address(depositor)), 0, "no shares minted");
        assertEq(vault.balanceOf(address(e)), 110 ether, "shareholder keeps 110 shares");
        assertEq(asset.balanceOf(address(vault)), 110 ether, "vault holds the seed");

        // The same deposit of 110 now mints the fair 100 shares (fee 10, not 11).
        uint256 shares = depositor.deposit(asset, vault, 110 ether);
        assertEq(shares, 100 ether, "deposit 110 mints 100");
        assertEq(vault.balanceOf(address(depositor)), 100 ether, "depositor holds 100");

        // The same redeem of 110 shares now pays the fair 100 assets (fee 10, not 11).
        vm.prank(address(e));
        uint256 assets = vault.redeem(110 ether, address(e));
        assertEq(assets, 100 ether, "redeem 110 pays 100");
        assertEq(asset.balanceOf(address(e)), 100 ether, "shareholder receives 100");
        assertEq(assets, vault.fairAssets(110 ether), "matches the fair formula");
        assertEq(shares, vault.fairShares(110 ether), "matches the fair formula");
        console2.log("patched deposit(110) shares", shares);
        console2.log("patched redeem(110) assets", assets);
    }

    /// Honest flows on the patched vault: deposit and redeem now charge the same fee as
    /// mint and withdraw. A deposit of previewMint(x) mints exactly x shares, a redeem of
    /// previewWithdraw(y) pays exactly y assets, and the vault keeps exactly the fee.
    function test_patched_depositRedeemMatchMintWithdraw() public {
        Asset asset = new Asset();
        As4626 vault = new As4626(asset);
        asset.mint(address(this), 1_000 ether);
        asset.approve(address(vault), type(uint256).max);

        // previewMint / previewWithdraw are unchanged (addBp on top of the net amount).
        assertEq(vault.previewMint(100 ether), 110 ether, "mint 100 costs 110");
        assertEq(vault.previewWithdraw(100 ether), 110 ether, "withdraw 100 burns 110");

        // deposit is now the inverse of mint, redeem the inverse of withdraw.
        assertEq(vault.previewDeposit(vault.previewMint(100 ether)), 100 ether, "deposit(previewMint(100)) = 100");
        assertEq(vault.previewRedeem(vault.previewWithdraw(100 ether)), 100 ether, "redeem(previewWithdraw(100)) = 100");
        assertEq(vault.previewDeposit(0), 0, "zero in, zero out");

        uint256 shares = vault.deposit(110 ether, address(this));
        assertEq(shares, 100 ether, "deposit 110 mints 100");
        assertEq(vault.totalSupply(), 100 ether, "supply 100");
        assertEq(asset.balanceOf(address(vault)), 110 ether, "vault took 110");

        uint256 assets = vault.redeem(55 ether, address(this));
        assertEq(assets, 50 ether, "redeem 55 pays 50");
        assertEq(vault.balanceOf(address(this)), 45 ether, "45 shares left");
        assertEq(vault.totalSupply(), 45 ether, "supply 45");
        assertEq(asset.balanceOf(address(this)), 1_000 ether - 110 ether + 50 ether, "user balance");
        assertEq(asset.balanceOf(address(vault)), 60 ether, "vault keeps 60: 45 backing + 10 + 5 fees");
    }
}
