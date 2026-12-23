// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MiniMerkleBuggy.insertOne()
// now stores the root it computes on the right-hand branch of the top level, so a
// tree that is more than half full publishes its real root in tree[4]. Everything
// else is the vulnerable file, including the Exploit and its deposits, except that
// run() mints the LOCKED-DEPOSIT marker only when allFundsLocked is true (the original
// mints totalLocked unconditionally, so it would report 10 ETH locked even when nothing is).
import "../patch/src/test/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop.sol";

// Patch verification for finding 60149 (Hinkal Merkle.sol: top root never stored once
// the tree is half full). The control (the bug on the original code) is the PoC's own
// test, test/60149-all-funds-become-irredeemable-when-the-tree-is-halfway-pop_exp.sol.
//
// Run (local, no fork): forge test --offline -vv
contract Hinkal60149PatchTest is Test {
    uint256 internal constant LEVELS = 4; // 16-leaf tree, root at level 4
    uint256 internal constant CAPACITY = 16;
    uint256 internal constant HALF = 8;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    function _hash(uint256 a, uint256 b) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(a, b)));
    }

    function _commitment(uint256 i) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode("commitment", i + 1)));
    }

    /// Independent reference tree over the first `n` leaves: every level is built
    /// bottom-up; an empty subtree is 0 (the same convention as insertOne's
    /// hash(prevHash, 0)). nodes[level][index].
    function _referenceTree(uint256[] memory leaves, uint256 n) internal pure returns (uint256[][] memory nodes) {
        nodes = new uint256[][](LEVELS + 1);
        nodes[0] = new uint256[](CAPACITY);
        for (uint256 i = 0; i < n; i++) nodes[0][i] = leaves[i];
        for (uint256 l = 1; l <= LEVELS; l++) {
            uint256 width = CAPACITY >> l;
            nodes[l] = new uint256[](width);
            for (uint256 i = 0; i < width; i++) {
                // a subtree with no inserted leaves stays 0
                if ((i << l) >= n) continue;
                nodes[l][i] = _hash(nodes[l - 1][2 * i], nodes[l - 1][2 * i + 1]);
            }
        }
    }

    /// Membership proof check: walk from leaf `idx` to the root of a 16-leaf tree.
    function _proves(uint256[][] memory nodes, uint256 idx, uint256 root) internal pure returns (bool) {
        uint256 cur = nodes[0][idx];
        for (uint256 l = 0; l < LEVELS; l++) {
            uint256 sibling = nodes[l][idx ^ 1];
            cur = (idx % 2 == 0) ? _hash(cur, sibling) : _hash(sibling, cur);
            idx /= 2;
        }
        return cur == root;
    }

    /// Same Exploit.run() as the PoC: 10 deposits cross the halfway point. On the
    /// patched tree the published root tree[4] is the real root, so every deposit's
    /// commitment can be proven and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        uint256[] memory leaves = new uint256[](CAPACITY);
        for (uint256 i = 0; i < 10; i++) leaves[i] = _commitment(i);
        uint256[][] memory ref = _referenceTree(leaves, 10);
        uint256 correctRoot = ref[LEVELS][0];

        // The harm is gone: the published root is set and equals the correct root.
        assertTrue(e.publishedRoot() != 0, "patched: published root must be non-zero");
        assertEq(e.publishedRoot(), correctRoot, "patched: published root == correct root");
        assertFalse(e.allFundsLocked(), "patched: funds are not locked");

        // Every one of the 10 deposits (including the two past halfway) has a valid
        // membership proof against the published root, so all 10 ETH stay redeemable.
        for (uint256 i = 0; i < 10; i++) {
            assertTrue(_proves(ref, i, e.publishedRoot()), "patched: commitment provable");
        }
        // The level-3 node keeps the left half's root, the sibling later proofs need.
        assertEq(e.frozenSubRoot(), ref[3][0], "patched: tree[3] is the left half's root");

        // The LOCKED-DEPOSIT marker (run()'s second CREATE) records nothing locked.
        address marker = vm.computeCreateAddress(address(e), 2);
        assertEq(MiniToken(marker).balanceOf(SINK), 0, "patched: no locked-deposit marker minted");

        // Same result as the PoC's own fixed variant (MiniMerkleFixed).
        MiniMerkleFixed fixedTree = new MiniMerkleFixed();
        for (uint256 i = 0; i < 10; i++) fixedTree.insert(_commitment(i));
        assertEq(e.publishedRoot(), fixedTree.tree(LEVELS), "patched root == MiniMerkleFixed root");

        emit log_named_uint("deposits made (wei)", e.totalLocked());
        emit log_named_uint("locked-deposit marker (wei)", MiniToken(marker).balanceOf(SINK));
        emit log_named_uint("patched published root (level 4)", e.publishedRoot());
        emit log_named_uint("reference root (level 4)", correctRoot);
    }

    /// Honest use of the patched tree: fill it leaf by leaf from 1 to 16. Up to half
    /// full the root is tree[3] and tree[4] is still unused (unchanged behaviour);
    /// past halfway tree[4] is written on every insert and always equals the
    /// reference root, and the newest leaf is provable against it.
    function test_patched_rootTracksEveryInsert() public {
        MiniMerkleBuggy merkle = new MiniMerkleBuggy();
        uint256[] memory leaves = new uint256[](CAPACITY);
        uint256 lastRoot;

        for (uint256 n = 1; n <= CAPACITY; n++) {
            leaves[n - 1] = _commitment(n - 1);
            merkle.insert(leaves[n - 1]);
            uint256[][] memory ref = _referenceTree(leaves, n);

            if (n <= HALF) {
                assertEq(merkle.tree(3), ref[3][0], "<= half: tree[3] is the root");
                assertEq(merkle.tree(4), 0, "<= half: level 4 not used yet");
            } else {
                uint256 root = merkle.tree(4);
                assertEq(root, ref[LEVELS][0], "> half: tree[4] is the root");
                assertTrue(root != lastRoot, "> half: root updates on every insert");
                assertTrue(_proves(ref, n - 1, root), "> half: newest leaf provable");
                assertTrue(_proves(ref, 0, root), "> half: first leaf still provable");
                lastRoot = root;
            }
        }
        assertEq(merkle.leafCount(), CAPACITY, "all 16 leaves inserted");
        emit log_named_uint("root after 16 inserts", merkle.tree(4));
    }
}
