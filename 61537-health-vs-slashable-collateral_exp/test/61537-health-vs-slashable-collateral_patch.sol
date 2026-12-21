// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): coverage() returns
// the minimum of currentCollateral and slashableCollateral, the reduced form of
// the cap CAP Labs shipped in PR #115. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61537-health-vs-slashable-collateral.sol";

// Patch verification for finding 61537 (coverage counted fresh collateral that
// liquidation could not slash). The control (the mismatch is reached on the
// original code) is the PoC's own test,
// test/61537-health-vs-slashable-collateral_exp.sol.
//
// Run offline: forge test --offline -vv
contract DelegationSlashPatchTest is Test {
    /// Same run, patched accounting: the 50 fresh deposit no longer lifts
    /// coverage to 150, so run() reverts and confirmed is never set.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        DelegationAccounting delegation = exploit.delegation();

        vm.expectRevert(bytes("fresh collateral did not improve health"));
        exploit.run();

        assertFalse(exploit.confirmed(), "harm invariant not reached");
        assertEq(delegation.currentCollateral(), 0, "run rolled back");
        assertEq(delegation.slashableCollateral(), 0, "run rolled back");
        assertEq(delegation.slashed(), 0, "liquidation never ran");
        assertEq(delegation.coverage(), 0, "coverage rolled back");
    }

    /// Honest deposits still work: mature collateral counts in full, a later
    /// fresh deposit raises current collateral without raising coverage, and
    /// liquidation still slashes the slashable amount.
    function test_patched_matureCoverageAndLiquidationStillWork() public {
        DelegationAccounting d = new DelegationAccounting();

        d.depositMatured(100);
        assertEq(d.currentCollateral(), 100, "mature current");
        assertEq(d.slashableCollateral(), 100, "mature slashable");
        assertEq(d.coverage(), 100, "mature coverage equals slashable");

        d.depositFresh(50);
        assertEq(d.currentCollateral(), 150, "fresh raises current");
        assertEq(d.slashableCollateral(), 100, "fresh stays unslashable");
        assertEq(d.coverage(), 100, "coverage capped at slashable");

        d.liquidate();
        assertEq(d.slashed(), 100, "slashable amount slashed");
        assertEq(d.currentCollateral(), 0, "current consumed");
        assertEq(d.slashableCollateral(), 0, "slashable consumed");
        assertEq(d.coverage(), 0, "coverage after liquidation");
    }
}
