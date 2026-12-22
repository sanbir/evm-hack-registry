// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PacketStore.burnPacketFromInventory
// writes the moved packet's new index and deletes the burned packet's index, as the Pashov
// recommendation asks. Everything else is the vulnerable file, including the Exploit and its run.
import {
    Exploit,
    PacketStore
} from "../patch/src/test/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause.sol";

// Patch verification for finding 62594 (stale _packetInventoryIdx after a swap-and-pop burn).
// The control (the moved packet becomes unremovable on the original code) is the PoC's own test,
// test/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62594PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant P1 = 101;
    uint256 internal constant P2 = 102;
    uint256 internal constant P3 = 103;
    uint256 internal constant P4 = 104;

    /// Same run, patched store: burning the moved packet P3 succeeds, so the exploit's check that
    /// the burn reverted fails and the whole run is rolled back. No stuck packet is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("harm not reproduced: buggy burn of moved packet must revert (OOB)"));
        e.run();

        // Rolled back: nothing deployed, no stuck packet marked at the sink.
        assertEq(e.packetStoreAddr(), address(0), "run rolled back");
        assertEq(e.markerAddr(), address(0), "no marker deployed");
        assertFalse(e.buggyBurnReverted(), "no reverted burn recorded");
        assertEq(e.sinkMarkerBalance(), 0, "no stuck packet recorded");

        // The exploit's exact sequence on the patched store: P3 stays removable.
        PacketStore store = new PacketStore();
        uint256[] memory ids = _ids3();
        store.addPacketsToInventory(ids);
        store.burnPacketFromInventory(P1);
        assertEq(store.inventoryLength(), 2, "array shrank");
        assertEq(store.inventoryAt(0), P3, "P3 moved into slot 0");
        assertEq(store.idxOf(P3), 0, "P3's index follows it (was a stale 2)");

        store.burnPacketFromInventory(P3);
        assertEq(store.inventoryLength(), 1, "P3 removed");
        assertEq(store.inventoryAt(0), P2, "P2 left");
        assertEq(store.idxOf(P2), 0, "P2's index follows it");
    }

    /// Honest inventory management still works: burning from the head, the middle and the tail,
    /// then adding new packets, keeps every recorded index equal to the packet's array slot, and
    /// the inventory drains to zero without a revert.
    function test_patched_inventoryIndicesStayConsistent() public {
        PacketStore store = new PacketStore();
        store.addPacketsToInventory(_ids3());
        _assertConsistent(store);

        // Burn the tail (no move): the burned packet's index is cleared.
        store.burnPacketFromInventory(P3);
        assertEq(store.inventoryLength(), 2);
        assertEq(store.idxOf(P3), 0, "burned tail index cleared");
        _assertConsistent(store);

        // Re-add P3 and add P4: no index collision (the case the finding describes).
        uint256[] memory more = new uint256[](2);
        more[0] = P3;
        more[1] = P4;
        store.addPacketsToInventory(more);
        assertEq(store.inventoryLength(), 4);
        _assertConsistent(store);

        // Burn the head (P4 moves into slot 0) and then a middle packet.
        store.burnPacketFromInventory(P1);
        assertEq(store.inventoryAt(0), P4, "P4 moved into slot 0");
        _assertConsistent(store);
        store.burnPacketFromInventory(P2);
        _assertConsistent(store);

        // Drain the rest.
        while (store.inventoryLength() > 0) {
            store.burnPacketFromInventory(store.inventoryAt(store.inventoryLength() - 1));
            _assertConsistent(store);
        }
        assertEq(store.inventoryLength(), 0, "inventory fully drained");
    }

    function _ids3() internal pure returns (uint256[] memory ids) {
        ids = new uint256[](3);
        ids[0] = P1;
        ids[1] = P2;
        ids[2] = P3;
    }

    function _assertConsistent(PacketStore store) internal view {
        uint256 n = store.inventoryLength();
        for (uint256 i = 0; i < n; i++) {
            assertEq(store.idxOf(store.inventoryAt(i)), i, "recorded index == array slot");
        }
    }
}
