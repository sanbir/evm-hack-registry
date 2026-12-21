// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.burn requires
// availableBalance() >= amount before decreasing totalSupplies, the check CAP Labs
// shipped in PR #96. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs. VaultFixed is unchanged.
import "../patch/src/test/61528-inconsistent-balance-tracking-in-vault-creates-dos-for-asset.sol";

// Patch verification for finding 61528 (Vault.burn drops totalSupplies below totalBorrows).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61528-inconsistent-balance-tracking-in-vault-creates-dos-for-asset_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61528PatchTest is Test {
    /// Same attack, patched Vault: the 15-token burn reverts, so supply never falls
    /// below borrows and the later 1-token borrow is never reached.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token asset = e.asset();
        Vault vault = e.vault();
        address bob = e.bob();

        vm.expectRevert(bytes("idle"));
        e.run();

        // run() rolled back to constructor state: nothing minted, borrowed, or donated.
        assertEq(vault.totalSupplies(), 0, "supply unchanged");
        assertEq(vault.totalBorrows(), 0, "borrows unchanged");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");
        assertEq(asset.balanceOf(bob), 0, "bob holds nothing");
        assertEq(asset.balanceOf(address(e)), 105 ether, "exploit still holds the seed");
        assertEq(e.borrowOpened(), false, "later borrow never recorded");
        assertEq(e.suppliesAfter(), 0, "supply snapshot unset");
        assertEq(e.borrowsAfter(), 0, "borrows snapshot unset");
    }

    /// Honest users can still mint, borrow, burn the idle 10, and borrow again
    /// after the same donation that used to brick the vault.
    function test_patched_idleBurnAndBorrowStillWork() public {
        Token asset = new Token("ASSET");
        Vault vault = new Vault(asset);
        address bob = address(0xB0B);

        asset.mint(address(this), 105 ether);
        asset.approve(address(vault), 100 ether);
        vault.mint(100 ether);
        vault.borrow(bob, 90 ether);
        assertEq(vault.availableBalance(), 10 ether, "idle 10");
        assertEq(asset.balanceOf(bob), 90 ether, "bob borrowed 90");

        // Same donation as the attack: idle stays 10, so a 15-token burn is rejected
        // and a 1-token borrow still opens.
        assertTrue(asset.transfer(address(vault), 5 ether), "donate");
        vm.expectRevert(bytes("idle"));
        vault.burn(address(this), 15 ether);
        assertEq(vault.totalSupplies(), 100 ether, "supply unchanged");
        assertEq(vault.totalBorrows(), 90 ether, "borrows unchanged");
        vault.borrow(bob, 1 ether);
        assertEq(vault.totalBorrows(), 91 ether, "borrow still opens");
        assertEq(asset.balanceOf(bob), 91 ether, "bob received the extra token");

        // Burning exactly the remaining idle 9 succeeds.
        vault.burn(address(this), 9 ether);
        assertEq(vault.totalSupplies(), 91 ether, "supply after idle burn");
        assertEq(vault.totalBorrows(), 91 ether, "borrows match supply");
        assertEq(vault.availableBalance(), 0, "no idle left");
    }
}
