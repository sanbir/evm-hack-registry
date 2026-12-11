// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TaikoL2Like.anchor() advances
// lastSyncedBlock on every new L1 block (`_l1BlockId > lastSyncedBlock`) instead of only
// once it is more than BLOCK_SYNC_THRESHOLD blocks ahead, as Taiko did in
// taikoxyz/taiko-mono PR #16543. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/31929-h-01-gas-issuance-is-inflated-and-will-halt-the-chain-or-lea.sol";

// Patch verification for finding 31929 (Taiko H-01, inflated gas issuance).
// The control (3x over-issuance and the L2_BASEFEE_MISMATCH brick on the original code)
// is the PoC's own test, test/31929-h-01-gas-issuance-is-inflated-and-will-halt-the-chain-or-lea_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31929PatchTest is Test {
    uint64 internal constant INITIAL_GAS_EXCESS = 500_000_000;
    uint256 internal constant TARGET = 60_000_000; // getConfig().gasTargetPerL1Block

    /// Same run, patched anchor(): each of the 5 calls issues exactly one L1 block's worth,
    /// so the Exploit's check that it measured 3x over-issuance fails and the run reverts.
    /// The same 5 anchors then accept the CORRECT basefee on every block: no divergence,
    /// no L2_BASEFEE_MISMATCH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TaikoL2Like l2 = e.l2();

        vm.expectRevert(bytes("expected exactly 3x over-issuance"));
        e.run();

        // The run was rolled back.
        assertEq(l2.gasExcess(), INITIAL_GAS_EXCESS, "gasExcess untouched");
        assertEq(l2.lastSyncedBlock(), 1, "lastSyncedBlock untouched");
        assertEq(e.actualCumulativeIssuance(), 0, "no issuance recorded");

        // Replay the same 5 L1 blocks (2..6), each time feeding anchor() the basefee a
        // CORRECT implementation computes (exactly one block's worth issued per L1 block).
        uint64 correctGasExcess = INITIAL_GAS_EXCESS;
        uint256 correctBasefee;
        for (uint64 l1BlockId = 2; l1BlockId <= 6; l1BlockId++) {
            (correctBasefee, correctGasExcess) = l2.previewCorrectAnchor(0, correctGasExcess);
            uint256 got = l2.anchor(l1BlockId, 0, correctBasefee); // reverts on a mismatch
            assertEq(got, correctBasefee, "basefee matches the correct one");
            assertEq(l2.gasExcess(), correctGasExcess, "gasExcess on the correct trajectory");
            assertEq(l2.lastSyncedBlock(), l1BlockId, "lastSyncedBlock advances every L1 block");
        }

        // 5 blocks x 60,000,000 issued: 500,000,000 - 300,000,000 = 200,000,000.
        assertEq(l2.gasExcess(), INITIAL_GAS_EXCESS - 5 * TARGET, "exactly 5 blocks issued, not 15");
        console2.log("patched gasExcess after 5 L1 blocks", l2.gasExcess());
    }

    /// The control scenario of the PoC's liveness test, on the patched code: after 3 anchors,
    /// the CORRECT basefee expectation is accepted on the next block and the one after.
    function test_patched_anchorAcceptsCorrectBasefee() public {
        TaikoL2Like l2 = new TaikoL2Like(INITIAL_GAS_EXCESS, 1);

        uint64 correctGasExcess = INITIAL_GAS_EXCESS;
        uint256 correctBasefee;
        for (uint64 l1BlockId = 2; l1BlockId <= 4; l1BlockId++) {
            (correctBasefee, correctGasExcess) = l2.previewCorrectAnchor(0, correctGasExcess);
            l2.anchor(l1BlockId, 0, correctBasefee);
        }

        (correctBasefee, correctGasExcess) = l2.previewCorrectAnchor(0, correctGasExcess);
        l2.anchor(5, 0, correctBasefee); // reverted with L2_BASEFEE_MISMATCH on the original code
        (correctBasefee, correctGasExcess) = l2.previewCorrectAnchor(0, correctGasExcess);
        l2.anchor(6, 0, correctBasefee);

        assertEq(l2.gasExcess(), correctGasExcess, "no divergence");
        assertEq(l2.gasExcess(), INITIAL_GAS_EXCESS - 5 * TARGET, "5 blocks issued");
    }

    /// Issuance follows elapsed L1 blocks: a gap of 3 L1 blocks issues 3 blocks' worth,
    /// a second L2 block in the same L1 block issues nothing, and the parent block's gas
    /// used is still added to the excess.
    function test_patched_issuesOncePerElapsedL1Block() public {
        TaikoL2Like l2 = new TaikoL2Like(INITIAL_GAS_EXCESS, 1);

        // L1 block 2: one block elapsed since lastSyncedBlock = 1.
        l2.anchor(2, 0, _basefee(INITIAL_GAS_EXCESS - TARGET));
        assertEq(l2.gasExcess(), INITIAL_GAS_EXCESS - TARGET, "1 block issued");
        assertEq(l2.lastSyncedBlock(), 2, "synced to 2");

        // L1 block 5: three L1 blocks elapsed (3, 4, 5).
        uint256 expected = INITIAL_GAS_EXCESS - 4 * TARGET;
        l2.anchor(5, 0, _basefee(expected));
        assertEq(l2.gasExcess(), expected, "3 more blocks issued");
        assertEq(l2.lastSyncedBlock(), 5, "synced to 5");

        // Another L2 block anchored to the same L1 block 5: no issuance, the parent's
        // 30,000,000 gas used raises the excess.
        expected += 30_000_000;
        l2.anchor(5, 30_000_000, _basefee(expected));
        assertEq(l2.gasExcess(), expected, "no issuance in the same L1 block");
        assertEq(l2.lastSyncedBlock(), 5, "still 5");

        // A wrong basefee is still rejected.
        vm.expectRevert(TaikoL2Like.L2_BASEFEE_MISMATCH.selector);
        l2.anchor(6, 0, 12345);
    }

    /// Same placeholder curve as TaikoL2Like._toBasefee (basefeeAdjustmentQuotient 8).
    function _basefee(uint256 gasExcess) internal pure returns (uint256) {
        if (gasExcess == 0) return 1;
        return (gasExcess * 1e18) / (8 * TARGET) + 1;
    }
}
