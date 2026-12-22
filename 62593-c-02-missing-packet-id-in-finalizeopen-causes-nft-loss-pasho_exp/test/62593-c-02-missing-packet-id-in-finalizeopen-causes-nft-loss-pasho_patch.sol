// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Packet.finalizeOpen() stores the
// packet being opened in packetIds[0] before calling addPacketsToInventory, the assignment
// Pashov's C-02 recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho.sol";

// Patch verification for finding 62593 (RipIt C-02, missing packet ID in finalizeOpen).
// The control (the open reverts and the NFT is stuck on the original code) is the PoC's own
// test, test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract MissingPacketIdPatchTest is Test {
    /// Same attack, patched Packet: finalizeOpen no longer reverts, so the PoC's
    /// `require(reverted, "finalizeOpen should revert")` fails and run() reverts as a whole.
    /// The user's NFT is never left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Packet packet = e.packet();
        PacketStore store = e.store();
        address user = e.user();
        uint256 id = e.packetId();

        vm.expectRevert(bytes("finalizeOpen should revert"));
        e.run();

        // Nothing changed: the user still holds the packet, no burn is in flight.
        assertEq(packet.ownerOf(id), user, "user keeps the NFT");
        assertFalse(packet.isStuck(id), "not stuck");
        assertEq(uint256(packet.burnTypeOf(id)), uint256(Packet.BurnType.NONE), "no pending burn");

        // The same two steps, taken one by one, now complete: the user's burn is followed by a
        // successful finalizeOpen from the manager (the Exploit), which files the real packet.
        vm.prank(user);
        packet.initiateBurn(id);
        assertEq(packet.ownerOf(id), address(packet), "NFT pulled in by initiateBurn");

        vm.prank(address(e));
        packet.finalizeOpen(id, new uint256[](0), "");

        assertTrue(store.inInventory(id), "packet added to inventory");
        assertFalse(store.inInventory(0), "no phantom packet 0");
        assertFalse(packet.isStuck(id), "open finalized, NFT not stuck");
        assertEq(uint256(packet.burnTypeOf(id)), uint256(Packet.BurnType.NONE), "burn cleared");
    }

    /// Honest flow on fresh contracts: mint, instant open, finalize. The patched finalizeOpen
    /// passes [packetId] to the store and completes.
    function test_patched_instantOpenFinalizes() public {
        PacketStore store = new PacketStore();
        Packet packet = new Packet(store); // this test contract is the allocation manager
        store.setValidType(1, true);
        address alice = makeAddr("alice");

        uint256 id = packet.mintTo(alice, 1);
        assertEq(packet.ownerOf(id), alice, "minted");

        vm.prank(alice);
        packet.initiateBurn(id);

        packet.finalizeOpen(id, new uint256[](0), "");

        assertTrue(store.inInventory(id), "inventory holds the opened packet");
        assertEq(uint256(packet.burnTypeOf(id)), uint256(Packet.BurnType.NONE), "burn completed");
        assertFalse(packet.isStuck(id), "not stuck");
    }

    /// Only the allocation manager may finalize, as before.
    function test_patched_finalizeOpenStillManagerOnly() public {
        PacketStore store = new PacketStore();
        Packet packet = new Packet(store);
        store.setValidType(1, true);
        address alice = makeAddr("alice");
        uint256 id = packet.mintTo(alice, 1);
        vm.prank(alice);
        packet.initiateBurn(id);

        vm.prank(alice);
        vm.expectRevert(bytes("only manager"));
        packet.finalizeOpen(id, new uint256[](0), "");
        assertTrue(packet.isStuck(id), "still awaiting finalize");
    }
}
