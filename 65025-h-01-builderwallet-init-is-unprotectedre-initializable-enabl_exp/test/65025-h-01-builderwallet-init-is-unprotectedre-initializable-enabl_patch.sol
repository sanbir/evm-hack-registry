// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BuilderWallet.init()
// reverts once builderAdmin is set (and rejects address(0)), and the admin can be
// rotated only by the current admin through setBuilderAdmin() - the fix Panoptic
// shipped for S-16 (panoptic-v2-core commit 249fb90). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    BuilderWallet,
    MiniToken,
    Errors
} from "../patch/src/test/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl.sol";

// Patch verification for finding 65025 (Panoptic Next-Core H-01).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65025PatchTest is Test {
    address internal constant LEGIT_ADMIN = address(0xBEEF);

    /// Same attack, patched wallet: the re-init reverts, so the attacker never
    /// becomes builderAdmin and the 500e18 fees stay in the wallet.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BuilderWallet wallet = e.wallet();
        MiniToken token = e.token();
        assertEq(wallet.builderAdmin(), LEGIT_ADMIN, "legit admin set at deploy");
        assertEq(token.balanceOf(address(wallet)), 500 ether, "wallet funded with fees");

        vm.expectRevert(Errors.AlreadyInitialized.selector);
        e.run();

        emit log_named_address("builderAdmin after attack", wallet.builderAdmin());
        emit log_named_uint("wallet balance after attack", token.balanceOf(address(wallet)));

        assertEq(wallet.builderAdmin(), LEGIT_ADMIN, "admin unchanged");
        assertEq(token.balanceOf(address(wallet)), 500 ether, "fees stay in the wallet");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.swept(), 0, "nothing swept");
    }

    /// The honest builder still controls the wallet: it can sweep the fees, and a
    /// direct sweep by anyone else still fails.
    function test_patched_builderCanStillSweep() public {
        Exploit e = new Exploit();
        BuilderWallet wallet = e.wallet();
        MiniToken token = e.token();

        vm.prank(address(0xBAD));
        vm.expectRevert(Errors.NotBuilder.selector);
        wallet.sweep(address(token), address(0xBAD));

        vm.prank(LEGIT_ADMIN);
        wallet.sweep(address(token), LEGIT_ADMIN);

        assertEq(token.balanceOf(LEGIT_ADMIN), 500 ether, "builder received its fees");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet swept");
    }

    /// First-time init still works (factory deploy path), a zero admin is rejected,
    /// and the admin can be handed over only by the current admin via setBuilderAdmin().
    function test_patched_initOnceAndAdminRotation() public {
        BuilderWallet wallet = new BuilderWallet(address(0xFAC7));

        vm.expectRevert(Errors.ZeroAddress.selector);
        wallet.init(address(0));

        wallet.init(LEGIT_ADMIN);
        assertEq(wallet.builderAdmin(), LEGIT_ADMIN, "first init sets the admin");

        vm.expectRevert(Errors.AlreadyInitialized.selector);
        wallet.init(address(this));

        vm.prank(address(0xBAD));
        vm.expectRevert(Errors.NotBuilder.selector);
        wallet.setBuilderAdmin(address(0xBAD));

        vm.prank(LEGIT_ADMIN);
        vm.expectRevert(Errors.ZeroAddress.selector);
        wallet.setBuilderAdmin(address(0));

        vm.prank(LEGIT_ADMIN);
        wallet.setBuilderAdmin(address(0xCAFE));
        assertEq(wallet.builderAdmin(), address(0xCAFE), "admin rotated by the admin");
    }
}
