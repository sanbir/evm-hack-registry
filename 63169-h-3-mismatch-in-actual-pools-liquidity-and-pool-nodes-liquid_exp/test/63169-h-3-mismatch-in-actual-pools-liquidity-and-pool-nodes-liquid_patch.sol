// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WalkerHost._settle (the inlined
// PoolWalker.settle) indexes the exclusive highTick as treeTick(highTick) - 1, the same leaf
// WalkerLib.modify marks, as Ammplify shipped in AmmplifyPublic commit 5298c90. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid.sol";

// Patch verification for finding 63169 (Ammplify H-3, wrong route in PoolWalker.settle).
// The control (the mismatch happens on the original code) is the PoC's own test,
// test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63169PatchTest is Test {
    uint128 internal constant LIQ = 1e18;

    /// Same run, patched settle: the right leaf modify marked (base 46, ticks [140, 150)) is
    /// minted into the pool, so the exploit's check that pool != node fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WalkerHost host = e.host();
        MockPool pool = e.pool();

        vm.expectRevert(bytes("mismatch: pool != node"));
        e.run();

        // The same maker position, settled by the patched walker: node and pool agree on both ends.
        host.modifyAndSettle(-150, 150, int128(LIQ));
        uint24 left = host.treeTickOf(-150); // 17 -> ticks [-150, -140)
        uint24 right = host.rightKeyWalker(150); // 46 -> ticks [140, 150)
        assertEq(left, 17, "left leaf");
        assertEq(right, 46, "right leaf");
        assertEq(int256(host.nodeNet(right)), int256(uint256(LIQ)), "node net on the right leaf");
        assertEq(pool.getLiq(140, 150), LIQ, "pool position exists on the right leaf");
        assertEq(pool.getLiq(-150, -140), LIQ, "pool position exists on the left leaf");
        assertFalse(host.nodeDirty(right), "right leaf settled");
        assertFalse(host.nodeDirty(left), "left leaf settled");
        // The leaf the vulnerable walk visited instead (base 47, [150, 160)) is untouched.
        assertEq(pool.getLiq(150, 160), 0, "no stray position");
        assertEq(int256(host.nodeNet(47)), 0, "no stray node liquidity");
        console2.log("patched pool liquidity on [140, 150)");
        console2.log(pool.getLiq(140, 150));
    }

    /// The patched walker settles every node it marks: two makers on disjoint ranges each get
    /// pool positions equal to the node accounting, on both the left and the right leaf.
    function test_patched_settleMatchesNodeAccounting() public {
        MockPool pool = new MockPool();
        WalkerHost host = new WalkerHost(pool, 64, 10);

        host.modifyAndSettle(-150, 150, int128(LIQ));
        host.modifyAndSettle(200, 300, int128(2 * LIQ));

        _assertSettled(host, pool, -150, 150, LIQ);
        _assertSettled(host, pool, 200, 300, 2 * LIQ);
    }

    function _assertSettled(WalkerHost host, MockPool pool, int24 lowTick, int24 highTick, uint128 amount)
        internal
        view
    {
        uint24 left = host.treeTickOf(lowTick);
        uint24 right = host.rightKeyWalker(highTick);
        // Leaf `base` covers ticks [(base - 32) * 10, (base - 32) * 10 + 10).
        int24 lLo = (int24(uint24(left)) - 32) * 10;
        int24 rLo = (int24(uint24(right)) - 32) * 10;
        assertEq(lLo, lowTick, "left leaf starts at lowTick");
        assertEq(rLo + 10, highTick, "right leaf ends at highTick");
        assertEq(int256(host.nodeNet(left)), int256(uint256(amount)), "left node net");
        assertEq(int256(host.nodeNet(right)), int256(uint256(amount)), "right node net");
        assertEq(pool.getLiq(lLo, lLo + 10), amount, "left pool position == node net");
        assertEq(pool.getLiq(rLo, rLo + 10), amount, "right pool position == node net");
        assertFalse(host.nodeDirty(left), "left settled");
        assertFalse(host.nodeDirty(right), "right settled");
    }
}
