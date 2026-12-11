// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BorrowMath.computeBorrows no
// longer prices a segment at its geometric-mean tick. It borrows the token amounts of the
// whole [lowTick, highTick] interval (the amount0/amount1 deltas between the two ends), as
// Ammplify did when it removed gmTick from Data.computeBorrows. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due.sol";

// Patch verification for finding 63177 (Ammplify H-11: segment-split borrows overstate
// taker fees). The control (the split run inflates the borrow base on the original code)
// is the PoC's own test, test/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmmplifySegmentBorrowPatchTest is Test {
    int24 internal constant LOW = -122880;
    int24 internal constant HIGH = 245760;
    uint256 internal constant LIQ = 1e18;
    uint256 internal constant RATE = (uint256(1) << 64) / 10; // 10%, as in the exploit

    /// Same run, patched math: the two-segment record books exactly the full-range borrow,
    /// so the exploit's check that splitting inflated the base fails and nothing is overcharged.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BorrowLedger full = e.fullRange();
        BorrowLedger split = e.splitRange();

        vm.expectRevert(bytes("split inflates total borrow notionals"));
        e.run();

        // The run was rolled back: nothing recorded on either ledger or in the exploit.
        assertEq(full.totalBorrowX() + full.totalBorrowY(), 0, "full ledger untouched");
        assertEq(split.totalBorrowX() + split.totalBorrowY(), 0, "split ledger untouched");
        assertEq(e.feeSplitX(), 0, "no split fee recorded");

        // The same two records the exploit makes, on the same patched ledgers.
        full.recordFullRange(LOW, HIGH, LIQ);
        split.recordSplitRange(LOW, HIGH, LIQ);
        assertEq(split.totalBorrowX(), full.totalBorrowX(), "split borrowX == full-range borrowX");
        assertEq(split.totalBorrowY(), full.totalBorrowY(), "split borrowY == full-range borrowY");

        // Harm gone: the taker's fee is the same however the range is stored.
        (uint256 feeFullX, uint256 feeFullY) = full.feeOn(RATE);
        (uint256 feeSplitX, uint256 feeSplitY) = split.feeOn(RATE);
        assertEq(feeSplitX, feeFullX, "same token0 fee");
        assertEq(feeSplitY, feeFullY, "same token1 fee");

        console2.log("patched borrowX (full = split)", full.totalBorrowX());
        console2.log("patched borrowY (full = split)", full.totalBorrowY());
        console2.log("patched feeX / feeY", feeFullX, feeFullY);
    }

    /// Honest takers: a range's borrow is the sum of its segments' borrows wherever the tree
    /// splits it, wider ranges borrow more, and fees stay proportional to the borrow.
    function test_patched_segmentBorrowsAddUpToFullRange() public {
        BorrowLedger ledger = new BorrowLedger();

        // Any split point (and multi-level splits) gives the same total.
        int24[5] memory mids = [int24(-61440), int24(-60), int24(0), int24(60), int24(184320)];
        ledger.recordFullRange(LOW, HIGH, LIQ);
        uint256 fullX = ledger.totalBorrowX();
        uint256 fullY = ledger.totalBorrowY();
        assertGt(fullX, 0, "borrows token0");
        assertGt(fullY, 0, "borrows token1");
        for (uint256 i = 0; i < mids.length; i++) {
            (uint256 x0, uint256 y0) = _borrow(ledger, LOW, mids[i]);
            (uint256 x1, uint256 y1) = _borrow(ledger, mids[i], HIGH);
            assertEq(x0 + x1, fullX, "borrowX adds up");
            assertEq(y0 + y1, fullY, "borrowY adds up");
        }

        _checkReportRanges(ledger);
        _checkWidths(ledger);

        // Fee = rate x borrow, on the corrected base.
        ledger.recordFullRange(LOW, HIGH, LIQ);
        (uint256 feeX, uint256 feeY) = ledger.feeOn(RATE);
        assertEq(feeX, (fullX * RATE) >> 64, "feeX");
        assertEq(feeY, (fullY * RATE) >> 64, "feeY");
    }

    /// The report's PoC ranges: [0..61440] fits one node, [60..61500] spans many.
    function _checkReportRanges(BorrowLedger ledger) internal {
        // They now borrow almost the same (no 17x gap), and the many-node sum is exact.
        (uint256 ax, uint256 ay) = _borrow(ledger, 0, 61440);
        uint256 bx;
        uint256 by;
        int24[12] memory nodes =
            [int24(60), 120, 240, 480, 960, 1920, 3840, 7680, 15360, 30720, 61440, 61500];
        for (uint256 i = 0; i + 1 < nodes.length; i++) {
            (uint256 sx, uint256 sy) = _borrow(ledger, nodes[i], nodes[i + 1]);
            bx += sx;
            by += sy;
        }
        (uint256 cx, uint256 cy) = _borrow(ledger, 60, 61500);
        assertEq(bx, cx, "multi-node borrowX == one-piece borrowX");
        assertEq(by, cy, "multi-node borrowY == one-piece borrowY");
        assertApproxEqRel(bx + by, ax + ay, 0.01e18, "within 1% of the aligned range");
    }

    function _checkWidths(BorrowLedger ledger) internal {
        // A wider range borrows more; an empty one borrows nothing.
        (uint256 wx, uint256 wy) = _borrow(ledger, -1000, 1000);
        (uint256 nx, uint256 ny) = _borrow(ledger, -500, 500);
        assertGt(wx, nx, "wider borrows more token0");
        assertGt(wy, ny, "wider borrows more token1");
        (uint256 zx, uint256 zy) = _borrow(ledger, 100, 100);
        assertEq(zx + zy, 0, "empty range");
    }

    function _borrow(BorrowLedger ledger, int24 low, int24 high) internal returns (uint256 x, uint256 y) {
        ledger.recordFullRange(low, high, LIQ);
        return (ledger.totalBorrowX(), ledger.totalBorrowY());
    }
}
