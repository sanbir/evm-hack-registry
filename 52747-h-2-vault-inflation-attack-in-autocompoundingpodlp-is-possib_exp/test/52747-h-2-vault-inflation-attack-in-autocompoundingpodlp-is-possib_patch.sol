// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Factory._depositMin
// mints the minimum shares to address(0xdead), as Peapods shipped in commit
// b40bcd6. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs. _depositMinFixed is left as the original control.
import "../patch/src/test/52747-h-2-vault-inflation-attack-in-autocompoundingpodlp-is-possib.sol";

// Patch verification for finding 52747 (dead shares minted to the caller).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52747-h-2-vault-inflation-attack-in-autocompoundingpodlp-is-possib_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52747PatchTest is Test {
    /// Same attack, patched Factory: the 1000 minimum shares go to 0xdead, so the
    /// attacker cannot withdraw them and the inflation run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        AutoCompoundingPodLp vault = e.vault();
        Victim victim = e.victim();

        vm.expectRevert(abi.encodeWithSelector(bytes4(0x4e487b71), uint256(0x11)));
        e.run();

        // The run was rolled back: victim and attacker still hold their 20 ether seeds.
        assertEq(asset.balanceOf(address(victim)), 20 ether, "victim seed intact");
        assertEq(asset.balanceOf(address(e)), 20 ether, "attacker seed intact");
        assertEq(vault.totalSupply(), 0, "vault unused after revert");
        assertEq(vault.balanceOf(address(e)), 0, "attacker holds no shares");
        assertEq(e.attackerProfit(), 0, "no profit recorded");
        assertEq(e.victimLoss(), 0, "no loss recorded");
        console2.log("victim after blocked run", asset.balanceOf(address(victim)));
        console2.log("attacker after blocked run", asset.balanceOf(address(e)));
    }

    /// An honest caller can still seed the vault through _depositMin, deposit, and
    /// redeem. The 1000 minimum shares stay at 0xdead and cannot be withdrawn.
    function test_patched_deadSharesStayAndHonestDepositWorks() public {
        Asset asset = new Asset();
        AutoCompoundingPodLp vault = new AutoCompoundingPodLp(asset);
        Factory factory = new Factory(asset, vault);

        asset.mint(address(this), 1000 + 20 ether);
        asset.approve(address(factory), 1000);
        factory._depositMin();

        assertEq(vault.balanceOf(address(0xdead)), 1000, "dead shares");
        assertEq(vault.balanceOf(address(this)), 0, "caller holds none");
        assertEq(vault.totalSupply(), 1000, "supply");
        assertEq(vault.totalAssets(), 1000, "assets");

        vm.expectRevert(abi.encodeWithSelector(bytes4(0x4e487b71), uint256(0x11)));
        vault.withdraw(999, address(this), address(this));

        asset.approve(address(vault), 20 ether);
        uint256 shares = vault.deposit(20 ether, address(this));
        assertEq(shares, 20 ether, "fair 1:1 mint against 1000 dead shares");
        assertEq(vault.balanceOf(address(this)), 20 ether, "honest shares");

        uint256 assetsOut = vault.redeem(shares, address(this), address(this));
        assertEq(assetsOut, 20 ether, "honest redeem");
        assertEq(asset.balanceOf(address(this)), 20 ether, "got the deposit back");
        assertEq(vault.balanceOf(address(0xdead)), 1000, "dead shares remain");
        assertEq(vault.totalAssets(), 1000, "minimum still locked");
        assertEq(vault.totalSupply(), 1000, "only dead shares left");
        console2.log("honest shares minted", shares);
        console2.log("honest assets redeemed", assetsOut);
    }
}
