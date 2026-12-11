// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MerkleBase.insert() and
// MerkleBase.insertMany() both require the leaf count after the insert to stay within
// 2^LEVELS, the checks Hinkal shipped in Merkle.sol. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua.sol";

// Patch verification for finding 60150 (Hinkal: commitments overwritten by overflowing the tree).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/60150-commitments-can-be-overwritten-by-overflowing-the-tree-qua_exp.sol.
//
// Run: forge test --offline -vv
contract MerkleOverflowPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant DEPOSIT = 1e18;

    /// Same attack, patched tree: the 4-leaf overflow batch reverts, which rolls back
    /// the whole run(), so no commitment is overwritten and nothing reaches the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("Tree is full."));
        e.run();

        // run() was rolled back entirely: no tree, no marker, no recorded harm.
        assertEq(address(e.tree()), address(0), "run() rolled back");
        assertFalse(e.overwritten(), "no commitment overwritten");
        assertEq(e.markerToSink(), 0, "no invalidated deposit");
    }

    /// The attack's two steps run separately against the patched tree: the legal
    /// 16-leaf fill succeeds, the overflow batch reverts, and the first depositor's
    /// commitment is still stored at MINIMUM_INDEX.
    function test_patched_overflowBatchRejectedFirstCommitmentKept() public {
        MerkleBase tree = new MerkleBase();
        bytes32[] memory fill16 = new bytes32[](16);
        for (uint256 i = 0; i < 16; i++) {
            fill16[i] = bytes32(DEPOSIT + i);
        }
        tree.insertMany(fill16);
        assertEq(tree.m_index(), 32, "tree full at 2^LEVELS");
        assertEq(tree.nodes(16), bytes32(DEPOSIT), "first commitment stored");

        bytes32[] memory extra4 = new bytes32[](4);
        for (uint256 i = 0; i < 4; i++) {
            extra4[i] = bytes32(DEPOSIT + 16 + i);
        }
        vm.expectRevert(bytes("Tree is full."));
        tree.insertMany(extra4);

        vm.expectRevert(bytes("Tree is full."));
        tree.insert(bytes32(DEPOSIT + 16));

        assertEq(tree.m_index(), 32, "no leaf past capacity");
        assertEq(tree.nodes(16), bytes32(DEPOSIT), "first commitment preserved");
        assertEq(tree.nodes(32), bytes32(0), "no node below the leaf level");
    }

    /// Honest use still works and the tree can now hold all 2^(LEVELS-1) = 16 leaves:
    /// 15 via insertMany plus the final leaf via insert(), with the stored root equal
    /// to an independently recomputed one.
    function test_patched_fillToCapacityStillWorks() public {
        MerkleBase tree = new MerkleBase();
        bytes32[] memory leaves = new bytes32[](16);
        for (uint256 i = 0; i < 16; i++) {
            leaves[i] = bytes32(DEPOSIT + i);
        }
        bytes32[] memory first15 = new bytes32[](15);
        for (uint256 i = 0; i < 15; i++) {
            first15[i] = leaves[i];
        }
        tree.insertMany(first15);
        tree.insert(leaves[15]); // the final leaf (index 31) is accepted
        assertEq(tree.m_index(), 32, "all 16 leaves inserted");

        for (uint256 i = 0; i < 16; i++) {
            assertEq(tree.nodes(16 + i), leaves[i], "leaf stored");
        }
        // Recompute the 4 levels of internal nodes (8 + 4 + 2 + 1) from the leaves.
        bytes32[] memory level = leaves;
        for (uint256 width = 8; width >= 1; width /= 2) {
            bytes32[] memory up = new bytes32[](width);
            for (uint256 j = 0; j < width; j++) {
                up[j] = keccak256(abi.encode(level[2 * j], level[2 * j + 1]));
                assertEq(tree.nodes(width + j), up[j], "internal node");
            }
            level = up;
        }
        assertEq(tree.nodes(1), level[0], "root at node 1");
    }
}
