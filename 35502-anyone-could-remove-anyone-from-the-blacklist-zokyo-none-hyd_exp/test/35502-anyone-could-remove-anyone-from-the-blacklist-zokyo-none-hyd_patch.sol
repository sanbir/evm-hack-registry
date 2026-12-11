// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HydroToken.removeAddrFromBlacklist
// now requires the caller to be the token admin, as Zokyo recommended. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd.sol";

// Patch verification for finding 35502 (Hydro remove_addr_from_blacklist has no owner check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35502PatchTest is Test {
    // The patched token's ADMIN constant (the holder of the protocol's Owner object).
    address constant ADMIN = 0x000000000000000000000000000000000000AD01;
    address constant HOLDER = address(0x3333);
    address constant RECEIVER = address(0x2222);

    /// Same attack, patched token: the blacklisted holder's removal call reverts with "owner",
    /// so the DenyList entry stays and the 1,000 HYDRO cannot move.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HydroToken token = e.token();
        address receiver = e.RECEIVER();
        assertTrue(token.denylist(address(e)), "setup: holder is blacklisted");
        assertEq(token.balanceOf(address(e)), 1000 ether, "setup: 1000 HYDRO frozen");

        vm.expectRevert(bytes("owner"));
        e.run();

        assertTrue(token.denylist(address(e)), "still on the DenyList");
        assertEq(token.balanceOf(address(e)), 1000 ether, "holder keeps the frozen 1000");
        assertEq(token.balanceOf(receiver), 0, "receiver got nothing");

        // The holder still cannot move the balance itself.
        vm.prank(address(e));
        vm.expectRevert(bytes("denied"));
        token.transfer(receiver, 1000 ether);
    }

    /// Any other non-admin caller is rejected too, even with a correct list.
    function test_patched_strangerCannotUnlist() public {
        HydroToken token = new HydroToken();
        token.mint(HOLDER, 1000 ether);
        token.blacklist(HOLDER);
        address[] memory listed = new address[](1);
        listed[0] = HOLDER;

        vm.prank(address(0x4444));
        vm.expectRevert(bytes("owner"));
        token.removeAddrFromBlacklist(listed, HOLDER);
        assertTrue(token.denylist(HOLDER), "still listed");
    }

    /// The admin can still unlist an address; the holder can then transfer again.
    function test_patched_adminCanUnlistAndTransferResumes() public {
        HydroToken token = new HydroToken();
        token.mint(HOLDER, 1000 ether);
        token.blacklist(HOLDER);
        address[] memory listed = new address[](1);
        listed[0] = HOLDER;

        vm.prank(HOLDER);
        vm.expectRevert(bytes("denied"));
        token.transfer(RECEIVER, 1 ether);

        vm.prank(ADMIN);
        token.removeAddrFromBlacklist(listed, HOLDER);
        assertFalse(token.denylist(HOLDER), "admin removed the entry");

        vm.prank(HOLDER);
        assertTrue(token.transfer(RECEIVER, 400 ether));
        assertEq(token.balanceOf(RECEIVER), 400 ether, "receiver credited");
        assertEq(token.balanceOf(HOLDER), 600 ether, "holder debited");

        // The admin still has to name an address that is on the list.
        token.blacklist(HOLDER);
        address[] memory other = new address[](1);
        other[0] = address(0x5555);
        vm.prank(ADMIN);
        vm.expectRevert(bytes("listed"));
        token.removeAddrFromBlacklist(other, HOLDER);
    }
}
