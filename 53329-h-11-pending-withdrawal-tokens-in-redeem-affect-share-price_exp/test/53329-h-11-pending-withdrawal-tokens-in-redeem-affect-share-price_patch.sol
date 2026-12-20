// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoVault.redeem
// locks the exiting shares' assets out of totalSupply and totalAssets, and
// topOff pays that locked amount. Everything else is byte-for-byte the
// vulnerable file, including OmoVaultFixed, the Exploit and the attack it runs.
import "../patch/src/test/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price.sol";

// Patch verification for finding 53329 (pending redeem stays in the share price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53329PatchTest is Test {
    /// Same attack, patched vault: redeem drops totalSupply to 100, so the PoC's
    /// own stale-supply check reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Bob bob = e.bob();
        OmoVault vault = e.vault();

        vm.expectRevert(bytes("supply stale"));
        e.run();

        assertEq(asset.balanceOf(address(e)), 0, "alice paid nothing");
        assertEq(asset.balanceOf(address(bob)), 0, "bob paid nothing");
        assertEq(e.aliceAssets(), 0, "run rolled back");
        assertEq(e.bobAssets(), 0, "no bob payout recorded");
        assertEq(vault.totalSupply(), 0, "vault supply rolled back");
        assertEq(vault.totalAssets(), 0, "vault assets rolled back");
        assertEq(asset.balanceOf(address(vault)), 0, "vault cash rolled back");
    }

    /// The patched vault still serves honest users: a pending redeem leaves the
    /// price, later yield belongs to the holder who stayed, and topOff pays the
    /// amount locked at request time.
    function test_patched_pendingRedeemLeavesThePrice() public {
        Asset asset = new Asset();
        OmoVault vault = new OmoVault(asset);
        Bob bob = new Bob();

        asset.mint(address(this), 200 ether);
        asset.approve(address(vault), 200 ether);
        vault.deposit(address(this), 100 ether);
        vault.deposit(address(bob), 100 ether);
        assertEq(vault.price(), 1 ether, "price 1 after deposits");

        vault.redeem(address(this), 100 ether);
        assertEq(vault.totalSupply(), 100 ether, "pending shares leave supply");
        assertEq(vault.totalAssets(), 100 ether, "locked assets leave the total");
        assertEq(vault.pendingShares(address(this)), 100 ether, "shares still pending");
        assertEq(vault.pendingAssets(address(this)), 100 ether, "100 assets locked");
        assertEq(vault.price(), 1 ether, "price stays 1 after redeem");

        asset.mint(address(this), 100 ether);
        asset.approve(address(vault), 100 ether);
        vault.accrue(100 ether);
        assertEq(vault.totalAssets(), 200 ether, "yield stays with remaining shares");
        assertEq(vault.price(), 2 ether, "price 2 after yield");

        uint256 alice = vault.topOff(address(this));
        uint256 bobGot = bob.withdraw(vault);

        assertEq(alice, 100 ether, "alice paid the locked 100");
        assertEq(bobGot, 200 ether, "bob keeps the yield");
        assertEq(asset.balanceOf(address(this)), 100 ether, "alice balance");
        assertEq(asset.balanceOf(address(bob)), 200 ether, "bob balance");
        assertEq(vault.totalSupply(), 0, "vault emptied");
        assertEq(vault.totalAssets(), 0, "no assets left");
        assertEq(asset.balanceOf(address(vault)), 0, "no cash left");
    }
}
