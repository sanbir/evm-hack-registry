// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Hil.burnFrom skips the
// allowance check when the caller is the registered minter (the fix Syntetika shipped
// in commit 9cdb8d7, verified by Cyfrin), Hil gains an owner-only setMinter, and the
// Exploit's deployment registers its Minter on hil. Exploit.run(), the attack, is unchanged.
import "../patch/src/test/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va.sol";

// Patch verification for finding 66047 (Minter.realizeLosses reverts on a missing
// vault-to-minter allowance). The control (the bug on the original code) is the PoC's own
// test, test/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66047PatchTest is Test {
    uint256 constant UNIT = 1e8;

    /// Same run, patched code: realizeLosses(30) now burns the loss, so the run's
    /// require(lossesReverted, "realized") fails and nothing is redeemed at the stale price.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Hil hil = e.hil();
        Base base = e.base();
        Vault vault = e.vault();
        assertEq(hil.allowance(address(vault), address(e.minter())), 0, "setup: vault never approved the minter");
        assertEq(hil.balanceOf(address(vault)), 300 * UNIT, "setup: 300 hil");
        assertEq(base.balanceOf(address(vault)), 270 * UNIT, "setup: 270 base");

        vm.expectRevert(bytes("realized"));
        e.run();

        // The whole run is rolled back: nobody was paid at the stale 300/300 price.
        assertEq(base.balanceOf(address(e)), 0, "redeemer got nothing at the stale price");
        assertEq(base.balanceOf(address(vault)), 270 * UNIT, "custody intact");
        assertEq(vault.shareOf(address(e)), 200 * UNIT, "shares not burned");
        assertEq(e.paid(), 0, "no payout recorded");
    }

    /// The loss path works without any vault approval, and the redeem that follows is fair:
    /// 200 of 300 shares against 270 base pays 180 and leaves 90 for the other depositor.
    function test_patched_realizeLossesBurnsWithoutAllowanceAndRedeemIsFair() public {
        Exploit e = new Exploit();
        Hil hil = e.hil();
        Base base = e.base();
        Vault vault = e.vault();
        Minter minter = e.minter();
        assertEq(hil.minter(), address(minter), "minter registered");
        assertEq(hil.allowance(address(vault), address(minter)), 0, "no allowance needed");

        vm.prank(address(e)); // the admin
        minter.realizeLosses(30 * UNIT);
        assertEq(hil.balanceOf(address(vault)), 270 * UNIT, "loss burned");
        assertEq(hil.totalSupply(), 270 * UNIT, "supply reduced");

        vm.prank(address(e)); // the 200-share depositor
        uint256 paid = vault.redeem(200 * UNIT);
        assertEq(paid, 180 * UNIT, "fair 180");
        assertEq(base.balanceOf(address(e)), 180 * UNIT, "redeemer received 180");
        assertEq(base.balanceOf(address(vault)), 90 * UNIT, "other depositor keeps 90");
    }

    /// The privilege stays narrow: only the admin can realize losses, only the token owner
    /// can register the minter, and any other spender still needs an allowance.
    function test_patched_privilegeStaysWithMinterAndOwner() public {
        Exploit e = new Exploit();
        Hil hil = e.hil();
        Vault vault = e.vault();
        Minter minter = e.minter();
        address stranger = address(0xCAFE);

        vm.prank(stranger);
        vm.expectRevert(bytes("admin"));
        minter.realizeLosses(30 * UNIT);

        vm.prank(stranger);
        vm.expectRevert(bytes("owner"));
        hil.setMinter(stranger);

        vm.prank(stranger);
        vm.expectRevert(bytes("ERC20InsufficientAllowance"));
        hil.burnFrom(address(vault), 1);

        assertEq(hil.balanceOf(address(vault)), 300 * UNIT, "nothing burned");
    }
}
