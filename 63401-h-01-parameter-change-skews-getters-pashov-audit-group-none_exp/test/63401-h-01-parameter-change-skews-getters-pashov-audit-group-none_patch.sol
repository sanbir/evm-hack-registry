// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ReserveModule.getLiquidityIndex
// accrues the elapsed time with the cached rateData.currentLiquidityRate, the same rate
// updateState books, instead of recomputing the rate from the live protocolFeeRate (the
// Pashov H-01 recommendation). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/63401-h-01-parameter-change-skews-getters-pashov-audit-group-none.sol";

// Patch verification for finding 63401 (RegnumAurum H-01, parameter change skews getters).
// The control (the getter is skewed on the original code) is the PoC's own test,
// test/63401-h-01-parameter-change-skews-getters-pashov-audit-group-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63401PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant RAY = 1e27;
    uint256 internal constant UTIL = 8e26;
    uint256 internal constant USAGE = 1e26;
    uint256 internal constant FEE0 = 1e26;
    uint256 internal constant FEE1 = 3e26;
    uint256 internal constant TOTAL_USAGE = 500 ether;
    uint256 internal constant SCALED_BALANCE = 1000 ether;

    /// Same run, patched getter: after the fee change getNormalizedIncome still equals
    /// the index updateState books, so the exploit's "skewed" check fails and the run
    /// (and its SKEW marker) is rolled back.
    function test_patched_exploitBlocked() public {
        vm.warp(365 days);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("getter not skewed by parameter change"));
        e.run();

        // The run was rolled back: no reserve, no marker, no accounting error recorded.
        assertEq(e.vulnAddr(), address(0), "run rolled back");
        assertEq(e.accountingError(), 0, "no accounting error");
        assertEq(e.sinkMarkerBalance(), 0, "nothing marked to the sink");

        // The same scenario, step by step, on a patched reserve: the depositor's
        // reported balance equals the booked one after the 10% -> 30% fee change.
        ReserveModule r = new ReserveModule(RAY, RAY, UTIL, USAGE, FEE0, TOTAL_USAGE);
        r.setNow(365 days);
        uint256 before = r.getNormalizedIncome();
        r.setProtocolFeeRate(FEE1);
        uint256 afterChange = r.getNormalizedIncome();
        r.updateState();
        uint256 booked = r.reserveLiquidityIndex();

        emit log_named_uint("getter income idx before fee change", before);
        emit log_named_uint("getter income idx after fee change ", afterChange);
        emit log_named_uint("index actually booked (cached rate)", booked);

        assertEq(before, 1.072e27, "booked-rate index before change");
        assertEq(afterChange, booked, "getter matches the booked index after the fee change");
        assertEq(booked, 1.072e27, "one year at 7.2%");
        assertEq(SCALED_BALANCE * afterChange / RAY, SCALED_BALANCE * booked / RAY, "depositor balance not understated");
        assertEq(SCALED_BALANCE * afterChange / RAY, 1072 ether, "depositor sees 1072");
    }

    /// The patched getter still accrues: between updates it returns exactly what the
    /// next updateState will book, and with no time elapsed it returns the stored index.
    function test_patched_getterTracksBookedIndex() public {
        ReserveModule r = new ReserveModule(RAY, RAY, UTIL, USAGE, FEE0, TOTAL_USAGE);
        assertEq(r.getNormalizedIncome(), RAY, "no time elapsed: stored index");

        // half a year: 0.072 * 0.5 linear income
        r.setNow(365 days / 2);
        uint256 predicted = r.getNormalizedIncome();
        assertGt(predicted, RAY, "income accrues in the view");
        r.updateState();
        assertEq(r.reserveLiquidityIndex(), predicted, "view predicted the booked index");
        assertEq(r.getNormalizedIncome(), predicted, "after update: stored index");

        // a fee change between updates does not move the view; the second half books the cached rate
        r.setProtocolFeeRate(FEE1);
        r.setNow(365 days);
        uint256 predicted2 = r.getNormalizedIncome();
        r.updateState();
        assertEq(r.reserveLiquidityIndex(), predicted2, "view predicted the second booking");
        assertGt(predicted2, predicted, "index keeps growing");
        emit log_named_uint("index after two half-year updates", predicted2);
    }
}
