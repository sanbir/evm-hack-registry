// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): checkLiquidatableAccounts
// writes each liquidatable account at the segment-relative offset `i - lowerBound`
// instead of the absolute index `i`. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import {
    LiquidationBranch,
    Exploit
} from "../patch/src/test/37994-liquidationbranchcheckliquidatableaccounts-executes-for-loop.sol";

// Patch verification for finding 37994 (Zaros LiquidationBranch.checkLiquidatableAccounts
// indexes its segment-sized output array with the absolute loop index).
// The control (the scan reverts on the original code) is the PoC's own test,
// test/37994-liquidationbranchcheckliquidatableaccounts-executes-for-loop_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37994PatchTest is Test {
    /// 30 active accounts with ids 100..129; the ones at indices 10..19 are liquidatable
    /// (the PoC's and the finding's scenario).
    function _populate(LiquidationBranch branch) internal {
        for (uint256 i = 0; i < 30; i++) {
            branch.addActiveAccount(uint128(100 + i), i >= 10 && i < 20);
        }
    }

    /// Same run, patched branch: checkLiquidatableAccounts(10, 20) no longer reverts, so the
    /// exploit's check that it reverted with Panic(0x32) fails and the run is rolled back.
    /// The scan of the second segment now returns its 10 liquidatable accounts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidationBranch branch = e.branch();

        vm.expectRevert(bytes("expected checkLiquidatableAccounts(10,20) to revert (bug)"));
        e.run();

        // The rolled-back run left no accounts; rebuild the same state it builds.
        assertEq(_activeCount(branch), 0, "run rolled back");
        _populate(branch);

        // The segment that panicked on the original code now returns its results.
        (bool ok, bytes memory ret) =
            address(branch).staticcall(abi.encodeCall(LiquidationBranch.checkLiquidatableAccounts, (10, 20)));
        assertTrue(ok, "segment [10,20) no longer reverts");
        uint128[] memory seg1 = abi.decode(ret, (uint128[]));
        assertEq(seg1.length, 10, "one slot per account in the segment");
        for (uint256 j = 0; j < 10; j++) {
            assertEq(seg1[j], uint128(110 + j), "every liquidatable account in [10,20) is reported");
        }
        console2.log("patched checkLiquidatableAccounts(10,20): first id, last id");
        console2.log(uint256(seg1[0]));
        console2.log(uint256(seg1[9]));
    }

    /// Paginated scanning works for every segment: each segment reports exactly its own
    /// liquidatable accounts at their relative positions, the first segment is unchanged,
    /// and a segment running past the end of the active list stops at the last account.
    function test_patched_everySegmentReportsItsAccounts() public {
        LiquidationBranch branch = new LiquidationBranch();
        // Sparse pattern: indices 3, 12, 17 and 25 are liquidatable.
        for (uint256 i = 0; i < 30; i++) {
            branch.addActiveAccount(uint128(100 + i), i == 3 || i == 12 || i == 17 || i == 25);
        }

        // lowerBound == 0: same result as the original code (offset == absolute index).
        uint128[] memory seg0 = branch.checkLiquidatableAccounts(0, 10);
        assertEq(seg0.length, 10);
        for (uint256 j = 0; j < 10; j++) {
            assertEq(seg0[j], j == 3 ? uint128(103) : 0);
        }

        uint128[] memory seg1 = branch.checkLiquidatableAccounts(10, 20);
        assertEq(seg1.length, 10);
        for (uint256 j = 0; j < 10; j++) {
            uint128 want = j == 2 ? uint128(112) : j == 7 ? uint128(117) : 0;
            assertEq(seg1[j], want);
        }

        // Segment overrunning the 30 active accounts: the loop stops at index 29.
        uint128[] memory seg2 = branch.checkLiquidatableAccounts(20, 35);
        assertEq(seg2.length, 15);
        for (uint256 j = 0; j < 15; j++) {
            assertEq(seg2[j], j == 5 ? uint128(125) : 0);
        }

        // The segments together report the same accounts as one full scan.
        uint128[] memory full = branch.checkLiquidatableAccounts(0, 30);
        assertEq(full.length, 30);
        for (uint256 i = 0; i < 30; i++) {
            uint128 fromSegment = i < 10 ? seg0[i] : i < 20 ? seg1[i - 10] : seg2[i - 20];
            assertEq(full[i], fromSegment, "segmented scan == full scan");
        }

        // An empty segment still returns an empty array.
        assertEq(branch.checkLiquidatableAccounts(7, 7).length, 0);
    }

    function _activeCount(LiquidationBranch branch) internal view returns (uint256 n) {
        while (true) {
            (bool ok,) = address(branch).staticcall(abi.encodeWithSignature("activeAccountIds(uint256)", n));
            if (!ok) return n;
            n++;
        }
    }
}
