// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched AegisVault: _transferRewardsToFarmingContract forwards BGT only when
// the vault is an approved sender (Pashov H-01). AegisVaultFixed in that file is
// unchanged. The control is the original test_bgt_transfer_freezes_the_withdrawal.
import {AegisVault, BGT, ERC20, Exploit, RewardsVault} from "../patch/src/test/41320-h-01-potential-issues-that-can-arise-from-bgt-being-reward-t.sol";

contract Finding41320PatchTest is Test {
    /// Same Exploit.run against the patched vault. withdraw pays the depositor, so the
    /// exploit's require that the exit failed reverts and the run rolls back. A direct
    /// withdraw of the same position then pays the 1,000 assets and leaves the 50 BGT
    /// in the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("withdraw reverted inside preAction"));
        e.run();

        assertEq(e.vault().shares(address(e)), 1000 ether, "reverted run left the shares");
        assertEq(e.asset().balanceOf(address(e.vault())), 1000 ether, "reverted run left the assets");
        assertEq(e.asset().balanceOf(address(e)), 0, "reverted run paid nothing");
        assertEq(e.bgt().balanceOf(e.farming()), 0, "reverted run forwarded nothing");

        AegisVault vault = e.vault();
        vm.prank(address(e));
        vault.withdraw(1000 ether);

        assertEq(e.asset().balanceOf(address(e)), 1000 ether, "depositor received 1000");
        assertEq(e.asset().balanceOf(address(e.vault())), 0, "vault paid the assets");
        assertEq(e.vault().shares(address(e)), 0, "shares burned");
        assertEq(e.vault().totalAssets(), 0, "total assets cleared");
        assertEq(e.bgt().balanceOf(address(e.vault())), 50 ether, "BGT stayed in the vault");
        assertEq(e.bgt().balanceOf(e.farming()), 0, "farming received no BGT");
        console2.log("patched exit paid");
        console2.log(e.asset().balanceOf(address(e)));
        console2.log("bgt kept");
        console2.log(e.bgt().balanceOf(address(e.vault())));
    }

    /// An honest depositor exits when the vault is not an approved sender, and the
    /// same function still forwards BGT when the vault is approved.
    function test_patched_unlistedVaultExitsAndListedVaultForwards() public {
        (ERC20 asset, BGT bgt, AegisVault vault, address farming) = _position(false);
        vault.withdraw(400 ether);
        assertEq(asset.balanceOf(address(this)), 400 ether, "unlisted: partial pay");
        assertEq(vault.shares(address(this)), 600 ether, "unlisted: shares left");
        assertEq(vault.totalAssets(), 600 ether, "unlisted: assets left");
        assertEq(asset.balanceOf(address(vault)), 600 ether, "unlisted: vault still holds 600");
        assertEq(bgt.balanceOf(address(vault)), 50 ether, "unlisted: 50 BGT kept");
        assertEq(bgt.balanceOf(farming), 0, "unlisted: farming empty");

        (ERC20 asset2, BGT bgt2, AegisVault vault2, address farming2) = _position(true);
        vault2.withdraw(1000 ether);
        assertEq(asset2.balanceOf(address(this)), 1000 ether, "listed: full pay");
        assertEq(vault2.shares(address(this)), 0, "listed: shares burned");
        assertEq(vault2.totalAssets(), 0, "listed: assets cleared");
        assertEq(asset2.balanceOf(address(vault2)), 0, "listed: vault paid out");
        assertEq(bgt2.balanceOf(address(vault2)), 0, "listed: vault forwarded BGT");
        assertEq(bgt2.balanceOf(farming2), 50 ether, "listed: farming received 50 BGT");
        console2.log("unlisted kept bgt");
        console2.log(bgt.balanceOf(address(vault)));
        console2.log("listed forwarded bgt");
        console2.log(bgt2.balanceOf(farming2));
    }

    function _position(bool listVault) internal returns (ERC20 asset, BGT bgt, AegisVault vault, address farming) {
        asset = new ERC20("Vault Asset", "ASSET");
        bgt = new BGT();
        RewardsVault rewards = new RewardsVault(bgt);
        farming = address(0xF00D);
        vault = new AegisVault(asset, bgt, rewards, farming);
        bgt.setWhitelisted(address(rewards), true);
        if (listVault) bgt.setWhitelisted(address(vault), true);
        bgt.mint(address(rewards), 50 ether);
        asset.mint(address(vault), 1000 ether);
        vault.seed(address(this), 1000 ether);
    }
}
