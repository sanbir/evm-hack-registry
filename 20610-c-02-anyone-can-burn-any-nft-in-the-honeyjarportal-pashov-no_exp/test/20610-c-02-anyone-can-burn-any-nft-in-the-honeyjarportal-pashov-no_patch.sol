// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HoneyJarPortal._debitFrom
// reverts with OwnerNotCaller unless honeyJar.ownerOf(tokenId) == msg.sender, then
// burns. That is the check HoneyJar shipped in HoneyJarPortal. Everything else is
// the vulnerable file, including Exploit.run and HoneyJarPortalFixed.
import "../patch/src/test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no.sol";

// Patch verification for finding 20610 (HoneyJarPortal._debitFrom burns any jar).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20610PatchTest is Test {
    /// Same attack, patched portal: sendFrom reverts, so run() rolls back. The same
    /// sendFrom after a mint leaves jar 7 with the victim and the 1000 USDC claimable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(HoneyJarPortal.OwnerNotCaller.selector);
        e.run();

        HoneyJar jar = e.jar();
        PaymentToken pay = e.pay();
        HoneyJarPortal portal = e.portal();
        assertEq(pay.balanceOf(address(jar)), 0, "mint rolled back");
        assertEq(jar.ownerOf(7), address(0), "no jar left minted");

        address victim = address(0xBEEF);
        jar.mint(victim, 7);
        jar.setBacking(7, 1000 ether);
        pay.mint(address(jar), 1000 ether);
        vm.prank(address(e));
        vm.expectRevert(HoneyJarPortal.OwnerNotCaller.selector);
        portal.sendFrom(address(e), 1, abi.encodePacked(address(e)), 7);

        assertEq(jar.ownerOf(7), victim, "victim still owns jar 7");
        assertEq(pay.balanceOf(address(jar)), 1000 ether, "1000 USDC still on the jar");
        assertEq(jar.backing(7), 1000 ether, "backing record intact");
        vm.prank(victim);
        jar.claim(7);
        assertEq(jar.backing(7), 0, "owner can still claim");
        assertEq(jar.ownerOf(7), victim, "claim does not clear the owner");
        console2.log("owner", jar.ownerOf(7));
        console2.log("backing left", pay.balanceOf(address(jar)));
    }

    /// The owner can still bridge their own jar. A different holder keeps theirs,
    /// and can still claim. Passing a mismatched _from does not block the owner:
    /// the shipped check reads ownerOf, not _from.
    function test_patched_ownerCanBridgeOwnJar() public {
        PaymentToken pay = new PaymentToken();
        HoneyJar jar = new HoneyJar();
        HoneyJarPortal portal = new HoneyJarPortal(jar);
        address owner = address(0xBEEF);
        address other = address(0xCAFE);

        jar.mint(owner, 7);
        jar.setBacking(7, 1000 ether);
        pay.mint(address(jar), 1000 ether);
        jar.mint(other, 8);
        jar.setBacking(8, 500 ether);

        vm.prank(owner);
        portal.sendFrom(address(0xDEAD), 1, abi.encodePacked(owner), 7);
        assertEq(jar.ownerOf(7), address(0), "owner's jar is burned");
        assertEq(jar.ownerOf(8), other, "the other jar is untouched");
        assertEq(pay.balanceOf(address(jar)), 1000 ether, "USDC stays on the jar contract");

        vm.prank(owner);
        vm.expectRevert(HoneyJarPortal.OwnerNotCaller.selector);
        portal.sendFrom(owner, 1, abi.encodePacked(owner), 8);
        assertEq(jar.ownerOf(8), other, "owner cannot burn the other jar");

        vm.prank(other);
        jar.claim(8);
        assertEq(jar.backing(8), 0, "the other holder can still claim");
        assertEq(jar.ownerOf(8), other, "claim leaves the owner in place");
        console2.log("burned", jar.ownerOf(7));
        console2.log("kept", jar.ownerOf(8));
        console2.log("usdc", pay.balanceOf(address(jar)));
    }
}
