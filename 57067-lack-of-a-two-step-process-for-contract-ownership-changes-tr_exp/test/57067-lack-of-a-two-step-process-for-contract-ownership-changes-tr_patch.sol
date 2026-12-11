// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.transferOwnership only
// stores pendingOwner, and the nominee becomes owner by calling acceptOwnership(). This is
// Trail of Bits' short-term recommendation for TOB-RES-2. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Token, HotOwner, Vault} from
    "../patch/src/test/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr.sol";

// Patch verification for finding 57067 (one-step ownership transfer in Reserve Main).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57067PatchTest is Test {
    address constant GUARDIAN = address(0xBEEF);

    /// Same attack, patched Vault: naming the attacker only nominates it, the owner's
    /// correction succeeds, and the attacker's sweep reverts with "owner".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vault vault = e.vault();
        Token token = e.token();
        address hot = address(e.hot());

        vm.expectRevert(bytes("owner"));
        e.run();

        assertEq(vault.owner(), hot, "owner unchanged");
        assertEq(token.balanceOf(address(vault)), 1000, "1000 stays in the vault");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(vault.taken(), 0, "nothing swept");
    }

    /// The attack's steps one by one on the patched Vault: the correction call now
    /// succeeds, the attacker cannot accept, and cannot sweep.
    function test_patched_ownerCanCorrectNomination() public {
        Token token = new Token();
        HotOwner hot = new HotOwner();
        Vault vault = new Vault(token, address(hot));
        token.mint(address(vault), 1000);

        hot.handOff(address(vault), address(this)); // the mistaken nomination
        assertEq(vault.owner(), address(hot), "nomination does not move ownership");
        assertEq(vault.pendingOwner(), address(this), "attacker is only pending");

        hot.handOff(address(vault), GUARDIAN); // the correction no longer reverts
        assertEq(vault.pendingOwner(), GUARDIAN, "pending is now the guardian");

        vm.expectRevert(bytes("not pending"));
        vault.acceptOwnership();
        vm.expectRevert(bytes("owner"));
        vault.sweep();

        assertEq(vault.owner(), address(hot), "owner unchanged");
        assertEq(token.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(vault)), 1000, "1000 stays in the vault");
    }

    /// An honest hand-off still works: nominate, accept, and the new owner can sweep;
    /// the previous owner has lost its rights and the pending slot is cleared.
    function test_patched_twoStepHandOffWorks() public {
        Token token = new Token();
        HotOwner hot = new HotOwner();
        Vault vault = new Vault(token, address(hot));
        token.mint(address(vault), 1000);

        hot.handOff(address(vault), GUARDIAN);
        vm.prank(GUARDIAN);
        vault.acceptOwnership();
        assertEq(vault.owner(), GUARDIAN, "guardian is owner");
        assertEq(vault.pendingOwner(), address(0), "pending cleared");

        vm.expectRevert(bytes("owner"));
        hot.handOff(address(vault), address(this)); // old owner has no rights left

        vm.prank(GUARDIAN);
        vault.sweep();
        assertEq(token.balanceOf(GUARDIAN), 1000, "new owner swept 1000");
        assertEq(token.balanceOf(address(vault)), 0, "vault emptied by its owner");
        assertEq(vault.taken(), 1000, "taken recorded");
    }
}
