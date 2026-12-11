// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): before the new borrow is added,
// the existing principal is scaled by the borrow index accrued since it was recorded
// (principle * newIndex / oldIndex), as the Sherlock finding recommends and as the
// destination chain already does. Everything else is byte-for-byte the vulnerable file.
import "../patch/src/test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.sol";

// Patch verification for finding 58397 (LEND H-28: a second cross-chain borrow of the same
// asset adds the new amount to the stale principal, dropping the accrued interest).
// The control (the interest is lost on the original code) is the PoC's own test,
// test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e_exp.sol.
//
// Run offline: forge test --offline -vv

/// The fixed update of an existing cross-chain borrow record on its own, with the values as
/// parameters. The PoC's model has no honest entry point (run() always uses principal 100,
/// index 1e18 -> 2e18 and a borrow of 10), so the general behaviour of the fixed expression
/// is checked here with the same arithmetic as the patched line.
contract BorrowRecord {
    uint256 public principle;
    uint256 public borrowIndex;

    /// First borrow: a new record at the current index.
    function open(uint256 amount, uint256 index) external {
        principle = amount;
        borrowIndex = index;
    }

    /// Subsequent borrow of the same asset (CrossChainRouter._handleValidBorrowRequest, found branch).
    function addBorrow(uint256 amount, uint256 newIndex) external {
        principle = (principle * newIndex) / borrowIndex + amount;
        borrowIndex = newIndex;
    }

    /// Debt at a given index (how LEND values a borrow record: principle * index / record index).
    function debtAt(uint256 index) external view returns (uint256) {
        return (principle * index) / borrowIndex;
    }
}

contract Finding58397PatchTest is Test {
    /// Same run, patched code: the recorded debt includes the interest accrued on the first
    /// borrow, so it equals the real debt (210) and the run's check that interest was lost fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("interest not lost"));
        e.run();

        // The run was rolled back: no understated debt was recorded.
        assertEq(e.recorded(), 0, "no recorded debt");
        assertEq(e.actual(), 0, "no actual debt");
        assertFalse(e.harmed(), "no shortfall recorded");

        // The same numbers through the fixed update: 100 * 2e18 / 1e18 + 10 = 210, not 110.
        BorrowRecord r = new BorrowRecord();
        r.open(100, 1e18);
        r.addBorrow(10, 2e18);
        assertEq(r.principle(), 210, "recorded debt = real debt");
        assertEq(r.borrowIndex(), 2e18, "index moved to the new borrow's index");
        console2.log("vulnerable recorded debt", uint256(110));
        console2.log("patched recorded debt", r.principle());
    }

    /// Honest borrowers: with no interest accrued the update is the plain sum the original code
    /// computed, and with interest the record always equals the debt a single record would show.
    function test_patched_subsequentBorrowKeepsAccruedDebt() public {
        // No time passed (index unchanged): identical to the original code.
        BorrowRecord flat = new BorrowRecord();
        flat.open(100e18, 1e18);
        flat.addBorrow(10e18, 1e18);
        assertEq(flat.principle(), 110e18, "no interest: principal + amount");

        // 5% interest accrued between two borrows.
        BorrowRecord r = new BorrowRecord();
        r.open(1000e18, 1e18);
        r.addBorrow(500e18, 1.05e18);
        assertEq(r.principle(), 1550e18, "1000 * 1.05 + 500");
        assertEq(r.borrowIndex(), 1.05e18, "index updated");

        // A third borrow after another 10% on the new index: the earlier interest is kept.
        r.addBorrow(100e18, 1.155e18);
        assertEq(r.principle(), 1805e18, "1550 * 1.10 + 100");

        // The record values the same at any later index as the borrows accrued separately:
        // 1000 from 1.00, 500 from 1.05, 100 from 1.155, valued at 1.2705.
        uint256 later = 1.2705e18;
        uint256 separate = (1000e18 * later) / 1e18 + (500e18 * later) / 1.05e18 + (100e18 * later) / 1.155e18;
        assertEq(r.debtAt(later), separate, "single record == separate records");
    }
}
