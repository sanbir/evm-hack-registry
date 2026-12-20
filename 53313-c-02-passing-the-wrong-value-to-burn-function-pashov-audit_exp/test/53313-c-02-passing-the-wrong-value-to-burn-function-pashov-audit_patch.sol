// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoVault.topOff burns
// record.shares instead of agentBalance, the change Pashov C-02 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs. OmoVaultFixed is left as the original control.
import "../patch/src/test/53313-c-02-passing-the-wrong-value-to-burn-function-pashov-audit.sol";

// Patch verification for finding 53313 (topOff burns the asset payout as shares).
// The control (the extra burn happens on the original code) is the PoC's own test,
// test/53313-c-02-passing-the-wrong-value-to-burn-function-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53313PatchTest is Test {
    /// Same run, patched vault: Alice's topOff burns 100 shares, Bob's 100 remain,
    /// so the exploit's check that the vault share balance is 0 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        OmoVault vault = e.vault();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        vm.expectRevert(bytes("bob shares burned"));
        e.run();

        // The run was rolled back: no escrow, no payout, the vault is empty.
        assertEq(asset.balanceOf(alice), 0, "alice unpaid after rollback");
        assertEq(asset.balanceOf(bob), 0, "bob unpaid after rollback");
        assertEq(asset.balanceOf(address(vault)), 0, "vault holds no assets");
        assertEq(vault.balanceOf(address(vault)), 0, "vault holds no shares");
        assertEq(vault.escrowed(bob), 0, "bob escrow cleared with the revert");

        // Replay the same two redeems without the exploit's buggy-value checks.
        vault.openRedeem(alice, 100 ether);
        vault.openRedeem(bob, 100 ether);
        asset.mint(address(vault), 400 ether);
        vault.topOff(alice);
        assertEq(asset.balanceOf(alice), 200 ether, "alice paid 200");
        assertEq(vault.balanceOf(address(vault)), 100 ether, "bob's 100 shares remain");
        assertEq(vault.escrowed(bob), 100 ether, "bob still recorded");
        assertEq(asset.balanceOf(address(vault)), 200 ether, "bob's 200 still payable");
        vault.topOff(bob);
        assertEq(asset.balanceOf(bob), 200 ether, "bob paid 200");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.balanceOf(address(vault)), 0, "no shares left");
    }

    /// An honest two-user redeem through the patched vault still pays both users
    /// the assets their shares are worth, and a single redeem at price 2 burns
    /// only that user's shares.
    function test_patched_topOffPaysEachEscrow() public {
        Asset asset = new Asset();
        OmoVault vault = new OmoVault(asset);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        vault.openRedeem(alice, 100 ether);
        vault.openRedeem(bob, 100 ether);
        asset.mint(address(vault), 400 ether);

        vault.topOff(alice);
        assertEq(asset.balanceOf(alice), 200 ether, "alice 200");
        assertEq(vault.balanceOf(address(vault)), 100 ether, "bob shares remain");
        assertEq(vault.totalSupply(), 100 ether, "supply after alice");
        assertEq(vault._totalAssets(), 200 ether, "assets after alice");

        vault.topOff(bob);
        assertEq(asset.balanceOf(bob), 200 ether, "bob 200");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.balanceOf(address(vault)), 0, "no shares left");
        assertEq(vault.totalSupply(), 0, "supply cleared");
        assertEq(vault.escrowed(alice), 0, "alice escrow cleared");
        assertEq(vault.escrowed(bob), 0, "bob escrow cleared");

        // One remaining holder: 50 shares at the same 2:1 backing still pay 100.
        Asset asset2 = new Asset();
        OmoVault vault2 = new OmoVault(asset2);
        vault2.openRedeem(alice, 50 ether);
        asset2.mint(address(vault2), 100 ether);
        vault2.topOff(alice);
        assertEq(asset2.balanceOf(alice), 100 ether, "single redeem paid");
        assertEq(vault2.balanceOf(address(vault2)), 0, "single redeem burned");
        assertEq(asset2.balanceOf(address(vault2)), 0, "single redeem emptied vault");
    }
}
