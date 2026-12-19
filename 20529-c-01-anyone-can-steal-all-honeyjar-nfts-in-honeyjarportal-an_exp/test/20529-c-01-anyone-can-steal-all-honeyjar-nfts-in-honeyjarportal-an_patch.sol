// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HoneyJarPortal._debitFrom
// requires honeyJar.ownerOf(tokenId) == msg.sender before safeTransferFrom, the
// owner check HoneyJar shipped in HoneyJarPortal. Everything else is the
// vulnerable file, including Exploit.run and HoneyJarPortalFixed.
import "../patch/src/test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.sol";

// Patch verification for finding 20529 (HoneyJarPortal._debitFrom missing owner check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20529PatchTest is Test {
    /// Same attack, patched portal: sendFrom reverts, so run() rolls back and the
    /// collector keeps jar #1 and its 1000 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("not owner"));
        e.run();

        HoneyJar jar = e.jar();
        PaymentToken pay = e.pay();
        assertEq(pay.balanceOf(address(e)), 0, "attacker unpaid");
        assertEq(pay.balanceOf(address(jar)), 0, "mint rolled back");
        assertEq(jar.ownerOf(1), address(0), "no jar left minted");

        // The calls run() makes, stopped at sendFrom, so the collector's state remains.
        // Cache the external reads: expectRevert only watches the next external call.
        HoneyJarPortal portal = e.portal();
        Collector collector = e.collector();
        bytes memory toAttacker = abi.encodePacked(address(e));
        jar.mint(address(collector), 1, 1000 ether);
        collector.approvePortal(address(portal));
        vm.expectRevert(bytes("not owner"));
        portal.sendFrom(address(collector), 1, toAttacker, 1);

        assertEq(jar.ownerOf(1), address(collector), "collector kept jar 1");
        assertEq(pay.balanceOf(address(jar)), 1000 ether, "1000 USDC stayed in the jar");
        assertEq(pay.balanceOf(address(e)), 0, "attacker still unpaid");
        console2.log("jar backing", pay.balanceOf(address(jar)));
        console2.log("owner", jar.ownerOf(1));
    }

    /// The owner can still send their own jar through the patched portal. The
    /// portal approval is still required; the new check only rejects other callers.
    function test_patched_ownerCanSendOwnJar() public {
        PaymentToken pay = new PaymentToken();
        HoneyJar jar = new HoneyJar(pay);
        HoneyJarPortal portal = new HoneyJarPortal(jar);
        Collector owner = new Collector(jar);
        Collector recipient = new Collector(jar);
        jar.mint(address(owner), 1, 1000 ether);
        owner.approvePortal(address(portal));

        owner.send(portal, address(recipient));

        assertEq(jar.ownerOf(1), address(recipient), "owner send delivered jar 1");
        assertEq(pay.balanceOf(address(jar)), 1000 ether, "backing still in the jar");
        assertEq(pay.balanceOf(address(recipient)), 0, "send does not pay USDC");
        console2.log("delivered to", jar.ownerOf(1));
        console2.log("backing left", pay.balanceOf(address(jar)));
    }
}
