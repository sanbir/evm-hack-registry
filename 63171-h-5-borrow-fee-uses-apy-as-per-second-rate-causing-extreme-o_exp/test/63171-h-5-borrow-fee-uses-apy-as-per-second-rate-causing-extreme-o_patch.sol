// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RateConfig.calculateRateX64
// returns a per-second rate (SPR = APR / 365 days), the unit the walker's
// `timeDiff * rate` expects. This is the fix Ammplify shipped in PR #40
// ("379-UseSPRDefaultFeeCurve": the default fee curve is stored as an SPR).
// Everything else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o.sol";

// Patch verification for finding 63171 (Ammplify H-5, APY used as a per-second rate).
// The control (the overcharge happens on the original code) is the PoC's own test,
// test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmmplifyBorrowFeeApyPatchTest is Test {
    uint256 constant PRINCIPAL = 50e18;

    /// Same run, patched curve: 1 second of borrowing costs 1 second of interest, which
    /// equals the annualized fee, so the run's `feePaid > correctFee` check reverts and
    /// the borrower keeps their collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken col = e.token();
        FeeSink sink = e.sink();
        FeeWalker walker = e.walker();

        vm.expectRevert(bytes("must overcharge vs annualized"));
        e.run();

        // Rolled back: no fee moved to the sink, nothing taken from the borrower.
        assertEq(col.balanceOf(address(sink)), 0, "sink got no fees");
        assertEq(col.balanceOf(address(e)), 0, "borrower state rolled back");
        assertEq(walker.lastColXPaid(), 0, "no fee booked");

        // The same 1-second charge, outside the run's assertions: it is the annualized amount.
        vm.startPrank(address(e));
        walker.openBorrow(100e18, 50e18, PRINCIPAL);
        col.mint(address(e), 10_000e18);
        col.approve(address(walker), type(uint256).max);
        uint256 paid = walker.chargeTrueFeeRate();
        vm.stopPrank();
        uint256 intended = walker.correctFeeX(1);
        emit log_named_uint("fee for 1 second (patched)", paid);
        emit log_named_uint("annualized fee for 1 second", intended);
        assertEq(paid, intended, "1s fee == annualized intent");
        assertLt(paid, 1e12, "1s fee is dust (< 1e-6 of a token)");
        assertEq(col.balanceOf(address(sink)), paid, "sink received exactly the fee");
    }

    /// The fee still accrues: a borrow held for a full year pays the annual rate
    /// (~22.86% of principal at this curve), not zero and not 31.5M times that.
    function test_patched_oneYearBorrowPaysAnnualRate() public {
        MockToken col = new MockToken();
        RateConfig rc = new RateConfig();
        FeeSink sink = new FeeSink();
        FeeWalker walker = new FeeWalker(rc, col, address(sink));
        col.mint(address(this), 1_000e18);
        col.approve(address(walker), type(uint256).max);

        walker.openBorrow(100e18, 50e18, PRINCIPAL); // accrual starts at block.timestamp - 1
        vm.warp(block.timestamp + 365 days - 1); // timeDiff = exactly 365 days
        uint256 paid = walker.chargeTrueFeeRate();

        uint256 annualFee = (PRINCIPAL * rc.ANNUAL_RATE_X64()) >> 64; // 11.428571428571431356e18
        emit log_named_uint("fee for 365 days (patched)", paid);
        emit log_named_uint("principal * APR", annualFee);
        assertApproxEqRel(paid, annualFee, 1e9, "one year of interest = APR"); // within 1e-9 (SPR rounding)
        assertLe(paid, annualFee, "never above the APR");
        assertEq(col.balanceOf(address(sink)), paid, "sink received the fee");
        assertEq(col.balanceOf(address(this)), 1_000e18 - paid, "borrower paid exactly the fee");
        assertEq(walker.timestamp(), block.timestamp, "accrual clock advanced");
    }
}
