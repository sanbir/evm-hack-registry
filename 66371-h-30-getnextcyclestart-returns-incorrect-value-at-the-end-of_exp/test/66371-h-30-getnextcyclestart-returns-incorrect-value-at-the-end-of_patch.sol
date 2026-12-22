// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GaugeRewardsDistributor.getNextCycleStart
// rounds the elapsed cycle count up and drops the extra + 1, as Pashov's H-30 recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    GaugeRewardsDistributor,
    MockToken,
    StakerB
} from "../patch/src/test/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of.sol";

// Patch verification for finding 66371 (getNextCycleStart is one duration late at a cycle boundary).
// The control (staker A takes the whole week on the original code) is the PoC's own test,
// test/66371-h-30-getnextcyclestart-returns-incorrect-value-at-the-end-of_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66371PatchTest is Test {
    uint256 internal constant TS = 1_784_893_842;
    uint256 internal constant WEEK = 7 days * 1e12; // the funded pot: DURATION * RATE

    /// Same run, patched helper: the roll at the boundary books one week, not two, so the
    /// exploit's check that leftover was doubled fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        GaugeRewardsDistributor gauge = e.gauge();
        MockToken token = e.token();

        vm.expectRevert(bytes("leftover doubled"));
        e.run();

        // Nothing moved: the gauge still holds the whole funded week.
        assertEq(token.balanceOf(address(gauge)), WEEK, "gauge keeps the funded week");
        assertEq(token.balanceOf(address(e)), 0, "staker A took nothing");
        assertEq(token.balanceOf(address(e.stakerB())), 0, "staker B untouched");

        // The same steps outside the exploit's checks: one week booked, split evenly.
        gauge.syncBoundary(address(e), address(e.stakerB()));
        assertEq(gauge.getNextCycleStart(), TS, "boundary returns the timestamp itself");
        gauge.roll();
        assertEq(gauge.periodFinish(), TS + 7 days, "periodFinish one duration out");
        assertEq(gauge.leftover(), WEEK, "leftover equals the funded week");
        gauge.settle();
        assertEq(token.balanceOf(address(e)), WEEK / 2, "staker A gets half");
        assertEq(token.balanceOf(address(e.stakerB())), WEEK / 2, "staker B gets half");
        assertEq(gauge.paidB(), WEEK / 2, "paidB");
        assertEq(token.balanceOf(address(gauge)), 0, "pot fully and fairly distributed");
        console2.log("patched leftover", gauge.leftover());
        console2.log("staker A paid", gauge.paidA());
        console2.log("staker B paid", gauge.paidB());
    }

    /// The patched helper still schedules cycles correctly away from the boundary: before the
    /// first cycle it returns firstCycleStart, mid-cycle it returns the next boundary (the same
    /// value the old code gave), and at every exact boundary it returns that boundary.
    function test_patched_nextCycleStartAtAndBetweenBoundaries() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        GaugeRewardsDistributor gauge = e.gauge();
        gauge.syncBoundary(address(e), address(e.stakerB()));
        uint256 first = gauge.firstCycleStart();
        assertEq(first, TS - 7 days, "first cycle started one duration ago");

        // Mid-cycle: next boundary, identical to the original floor + 1 formula.
        vm.warp(TS + 1);
        assertEq(gauge.getNextCycleStart(), TS + 7 days, "one second in: next boundary");
        vm.warp(TS + 3 days);
        assertEq(gauge.getNextCycleStart(), TS + 7 days, "mid-cycle: next boundary");
        vm.warp(TS + 7 days - 1);
        assertEq(gauge.getNextCycleStart(), TS + 7 days, "last second: next boundary");

        // Exact boundaries return themselves, and match the PoC's reference helper.
        for (uint256 k = 1; k <= 4; k++) {
            uint256 b = first + k * 7 days;
            vm.warp(b);
            assertEq(gauge.getNextCycleStart(), b, "exact boundary returns itself");
            assertEq(gauge.getNextCycleStart(), gauge.getNextCycleStartFixed(), "matches fixed helper");
        }

        // At firstCycleStart itself (zero elapsed) the first cycle is the one starting now.
        vm.warp(first);
        assertEq(gauge.getNextCycleStart(), first, "zero elapsed returns firstCycleStart");
    }

    /// An honest roll at a later boundary (two cycles after firstCycleStart) also books exactly
    /// one week: periodFinish is one duration out and the funded week is split evenly.
    function test_patched_rollAtLaterBoundarySplitsTheWeek() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        GaugeRewardsDistributor gauge = e.gauge();
        gauge.syncBoundary(address(e), address(e.stakerB()));

        vm.warp(TS + 7 days);
        assertEq(gauge.getNextCycleStart(), TS + 7 days, "second boundary returns itself");
        gauge.roll();
        assertEq(gauge.periodFinish(), TS + 14 days, "one duration out");
        assertEq(gauge.leftover(), WEEK, "one week booked");
        gauge.settle();
        assertEq(gauge.paidA(), WEEK / 2, "A gets half");
        assertEq(gauge.paidB(), WEEK / 2, "B gets half");
        assertEq(e.token().balanceOf(address(gauge)), 0, "pot distributed");
    }
}
