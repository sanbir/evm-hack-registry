// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AFiBase.withdraw requires the
// vault's oToken balance to cover the computed entitlement and reverts otherwise, the fix
// Aarna shipped after the Zokyo audit. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the withdraw it performs.
import "../patch/src/test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a.sol";

// Patch verification for finding 37167 (AFiBase.withdraw pays a short balance and burns
// the full shares). The control (the under-payment happens on the original code) is the
// PoC's own test, test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37167PatchTest is Test {
    /// Same run, patched vault: the 400-token balance cannot cover the 1000 entitlement,
    /// so withdraw reverts. The user keeps all 1000 shares and nothing is half-paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AFiBase vault = e.vault();
        OToken token = e.token();
        assertEq(token.balanceOf(address(vault)), 400 ether, "setup: vault holds 400");
        assertEq(vault.sharesOf(address(e)), 1000 ether, "setup: user owns 1000 shares");

        vm.expectRevert(bytes("insufficient oToken"));
        e.run();

        // The withdraw was rolled back: shares and accounting intact, no partial payout.
        assertEq(vault.sharesOf(address(e)), 1000 ether, "shares kept");
        assertEq(vault.totalShares(), 1000 ether, "total shares kept");
        assertEq(vault.accountedAssets(), 1000 ether, "accounted assets kept");
        assertEq(token.balanceOf(address(e)), 0, "nothing paid short");
        assertEq(token.balanceOf(address(vault)), 400 ether, "vault balance untouched");
        console2.log("patched: shares kept", vault.sharesOf(address(e)) / 1 ether);
    }

    /// Honest users: a covered withdraw pays exactly the pro-rata entitlement and burns
    /// only the shares redeemed; a short vault reverts and pays the full amount once funded.
    function test_patched_withdrawPaysFullEntitlement() public {
        OToken token = new OToken();
        AFiBase vault = new AFiBase(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(address(vault), 1500 ether);
        vault.deposit(alice, 1000 ether, 1000 ether);
        vault.deposit(bob, 500 ether, 500 ether);

        // Alice redeems half her shares: 1500 * 500 / 1500 = 500.
        vm.prank(alice);
        assertEq(vault.withdraw(500 ether), 500 ether, "alice paid 500");
        assertEq(token.balanceOf(alice), 500 ether, "alice balance");
        assertEq(vault.sharesOf(alice), 500 ether, "alice keeps 500 shares");
        assertEq(vault.lastPaid(), vault.lastFair(), "paid == fair");

        // Bob redeems all: 1000 * 500 / 1000 = 500.
        vm.prank(bob);
        assertEq(vault.withdraw(500 ether), 500 ether, "bob paid 500");
        assertEq(token.balanceOf(address(vault)), 500 ether, "vault holds alice's 500");

        // A shortfall now reverts instead of paying less: 100 leaves the vault.
        vm.prank(address(vault));
        token.transfer(address(0xdead), 100 ether);
        vm.prank(alice);
        vm.expectRevert(bytes("insufficient oToken"));
        vault.withdraw(500 ether);
        assertEq(vault.sharesOf(alice), 500 ether, "shares kept on revert");

        // Once the vault is topped up, the same withdraw pays the full 500.
        token.mint(address(vault), 100 ether);
        vm.prank(alice);
        assertEq(vault.withdraw(500 ether), 500 ether, "alice paid the full 500");
        assertEq(token.balanceOf(alice), 1000 ether, "alice received 1000 in total");
        assertEq(vault.totalShares(), 0, "all shares redeemed");
        assertEq(vault.accountedAssets(), 0, "all assets paid out");
    }
}
