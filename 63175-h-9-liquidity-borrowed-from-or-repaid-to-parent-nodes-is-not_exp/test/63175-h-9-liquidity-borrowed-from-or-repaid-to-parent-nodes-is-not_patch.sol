// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when solveLiq borrows from the
// parent it flags the node (sibDirty), and the settle walk then also visits the sibling,
// applies its preBorrow to borrowed and mints its pool liquidity. This is the shape of
// Ammplify's fix for Sherlock issue 424 (PR #44: dirtyWithSib + LiqWalkerLite.solveSibLiq
// in the PoolWalker). Everything else, including the Exploit, is the vulnerable file.
import "../patch/src/test/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not.sol";

// Patch verification for finding 63175 (H-9). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/63175-h-9-liquidity-borrowed-from-or-repaid-to-parent-nodes-is-not_exp.sol.
//
// Run: forge test --offline -vv
contract AmmplifyParentBorrowPatchTest is Test {
    /// Same attack, patched code: the sibling is settled, so the run's
    /// require(siblingPoolLiq == 0) fails and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("sibling never minted in pool"));
        e.run();
        assertFalse(e.accountingBroken(), "no broken accounting recorded");

        // Replay the exact call sequence of Exploit.run() against a patched host and check
        // the harm itself: the sibling's pool liquidity now matches its accounting.
        MockPool pool = new MockPool();
        LiqHost host = new LiqHost(pool);
        bytes32 L = host.KEY_L();
        bytes32 R = host.KEY_R();
        bytes32 P = host.KEY_P();

        host.setMaker(R, 300e18);
        host.setMaker(P, 100e18);
        host.settleRouteRight();
        host.setMaker(R, 50e18);
        host.takerTakeRight(100e18);
        assertEq(host.preBorrowOf(L), 50e18, "solveLiq still lends 50e18 to the sibling");

        host.settleRouteRight();

        assertEq(host.preBorrowOf(L), 0, "sibling preBorrow applied");
        assertEq(host.netOf(L), 50e18, "sibling net = borrowed 50e18");
        assertEq(host.poolLiqOf(L), 50e18, "sibling minted in pool");
        assertEq(host.poolLiqOf(L), host.netOf(L), "sibling pool == accounting");
        assertEq(host.poolLiqOf(R), host.netOf(R), "right pool == accounting");
        emit log_named_int("sibling L pool liq", host.poolLiqOf(L));
        emit log_named_int("sibling L net liq", host.netOf(L));
    }

    /// Honest flow without a borrow: the settle walk does not touch the sibling and settles
    /// the route exactly as before.
    function test_patched_settleWithoutBorrowUnchanged() public {
        MockPool pool = new MockPool();
        LiqHost host = new LiqHost(pool);
        bytes32 L = host.KEY_L();
        bytes32 R = host.KEY_R();
        bytes32 P = host.KEY_P();

        host.setMaker(R, 300e18);
        host.setMaker(P, 100e18);
        host.settleRouteRight();
        host.takerTakeRight(100e18); // net 200e18 >= 0: no borrow
        host.settleRouteRight();

        assertEq(host.poolLiqOf(R), 200e18, "right = 300 maker - 100 taker");
        assertEq(host.poolLiqOf(P), 100e18, "parent unchanged");
        assertEq(host.poolLiqOf(L), 0, "sibling untouched");
        assertEq(host.preBorrowOf(L), 0, "no preBorrow");
    }

    /// The sibling is settled once: a second settle walk after the borrow does not mint again.
    function test_patched_siblingSettledOnce() public {
        MockPool pool = new MockPool();
        LiqHost host = new LiqHost(pool);
        bytes32 L = host.KEY_L();
        bytes32 R = host.KEY_R();

        host.setMaker(R, 10e18);
        host.takerTakeRight(40e18); // borrows 30e18 from the parent
        host.settleRouteRight();
        assertEq(host.poolLiqOf(L), 30e18, "sibling minted its borrowed share");
        host.settleRouteRight();
        assertEq(host.poolLiqOf(L), 30e18, "no double mint");
        assertEq(host.poolLiqOf(R), 0, "right = 10 maker + 30 borrowed - 40 taker");
    }
}
