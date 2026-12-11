// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AsSequentialSet.remove clears
// index[o] (the line Astrolab added in its fixes-review commit f34c311), and removeAt gives
// the member it swaps into the freed slot its new index. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking.sol";

// Patch verification for finding 58098 (Astrolab: accounts not removed from roles on revoke).
// The control (the revoked admin keeps the role and drains the vault on the original code) is
// the PoC's own test, test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking_exp.sol.
//
// Run offline: forge test --offline -vv
contract AstrolabRoleRevokePatchTest is Test {
    address internal constant NEW_ADMIN = address(0xA11CE);

    /// Same attack, patched set: after revokeSelf the old admin no longer passes hasRole, so the
    /// exploit's check that the role "sticks" fails and the whole run is rolled back. Replaying the
    /// same steps by hand, the revoked admin's drain reverts and the vault keeps its 1000 tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RoleVault vault = e.vault();
        MockToken token = e.token();
        OldAdmin oldAdmin = e.oldAdmin();
        bytes32 admin = vault.DEFAULT_ADMIN_ROLE();

        vm.expectRevert(bytes("role should still stick (bug)"));
        e.run();

        assertEq(token.balanceOf(address(oldAdmin)), 0, "nothing stolen");
        assertFalse(e.stillHasRole(), "run rolled back");

        // The same steps, one by one, so the treasury is actually there to steal.
        token.mint(address(vault), 1000 ether);
        oldAdmin.grant(NEW_ADMIN);
        assertEq(vault.memberCount(admin), 2, "two admins");
        oldAdmin.revokeSelf();

        assertFalse(vault.hasRole(admin, address(oldAdmin)), "old admin revoked");
        assertTrue(vault.hasRole(admin, NEW_ADMIN), "new admin kept");
        assertEq(vault.memberCount(admin), 1, "one admin");

        vm.expectRevert(bytes("not admin"));
        oldAdmin.drain(address(oldAdmin), 1000 ether);

        assertEq(token.balanceOf(address(vault)), 1000 ether, "vault keeps treasury");
        assertEq(token.balanceOf(address(oldAdmin)), 0, "revoked admin got nothing");
        console2.log("vault balance after blocked drain", token.balanceOf(address(vault)));
    }

    /// Honest ownership handoff: the new admin (moved from slot 2 to slot 1 by swap-and-pop)
    /// keeps the role, can withdraw, and can revoke and re-grant roles.
    function test_patched_handoffKeepsNewAdmin() public {
        MockToken token = new MockToken();
        RoleVault vault = new RoleVault(token, address(this));
        bytes32 admin = vault.DEFAULT_ADMIN_ROLE();
        token.mint(address(vault), 1000 ether);

        vault.grantRole(admin, NEW_ADMIN);
        vault.revokeRole(admin, address(this));
        assertFalse(vault.hasRole(admin, address(this)), "old admin revoked");
        assertTrue(vault.hasRole(admin, NEW_ADMIN), "new admin kept");

        vm.expectRevert(bytes("not admin"));
        vault.adminWithdraw(address(this), 1 ether);

        vm.prank(NEW_ADMIN);
        vault.adminWithdraw(NEW_ADMIN, 400 ether);
        assertEq(token.balanceOf(NEW_ADMIN), 400 ether, "new admin withdraws");

        // The new admin can bring the old one back and remove it again.
        vm.prank(NEW_ADMIN);
        vault.grantRole(admin, address(this));
        assertTrue(vault.hasRole(admin, address(this)), "re-granted");
        vm.prank(NEW_ADMIN);
        vault.revokeRole(admin, address(this));
        assertFalse(vault.hasRole(admin, address(this)), "revoked again");
        assertEq(vault.memberCount(admin), 1, "one admin");
    }

    /// Set bookkeeping stays consistent: removing the first, middle or last of several members
    /// removes exactly that member, and every remaining member keeps the role.
    function test_patched_membershipConsistentAfterRemovals() public {
        MockToken token = new MockToken();
        RoleVault vault = new RoleVault(token, address(this));
        bytes32 role = keccak256("OPERATOR");
        address a = address(0xA);
        address b = address(0xB);
        address c = address(0xC);
        address d = address(0xD);

        vault.grantRole(role, a);
        vault.grantRole(role, b);
        vault.grantRole(role, c);
        vault.grantRole(role, d);
        assertEq(vault.memberCount(role), 4, "four members");

        vault.revokeRole(role, b); // middle: d moves into b's slot
        assertFalse(vault.hasRole(role, b), "b removed");
        assertTrue(vault.hasRole(role, a) && vault.hasRole(role, c) && vault.hasRole(role, d), "others kept");

        vault.revokeRole(role, a); // first: c moves into a's slot
        assertFalse(vault.hasRole(role, a), "a removed");
        assertTrue(vault.hasRole(role, c) && vault.hasRole(role, d), "c, d kept");

        vault.revokeRole(role, c); // last
        assertFalse(vault.hasRole(role, c), "c removed");
        assertTrue(vault.hasRole(role, d), "d kept");
        assertEq(vault.memberCount(role), 1, "one member");

        // A removed member can be added back and is counted once.
        vault.grantRole(role, b);
        assertTrue(vault.hasRole(role, b), "b re-added");
        assertFalse(vault.hasRole(role, a) || vault.hasRole(role, c), "a, c still out");
        assertEq(vault.memberCount(role), 2, "two members");
    }
}
