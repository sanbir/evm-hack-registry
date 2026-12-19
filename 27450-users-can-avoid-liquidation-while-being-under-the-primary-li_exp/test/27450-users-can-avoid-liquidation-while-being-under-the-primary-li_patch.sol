// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched ShortBook: a flagged merge reverts while the post-merge c-ratio is
// still under primaryLiquidationCR, and clears the flag only once the position
// is healthy. Same rule as ShortRecordFacet.combineShorts. The Exploit and the
// attack in run() are unchanged.
import "../patch/src/test/27450-users-can-avoid-liquidation-while-being-under-the-primary-li.sol";

// Patch verification for finding 27450 (last short record refreshes updatedAt).
// The control (the dust fill dodges liquidation on the original code) is the
// PoC's own test, test/27450-users-can-avoid-liquidation-while-being-under-the-primary-li_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding27450PatchTest is Test {
    // LibOrders.STARTING_TIME + 20 hours. Same clock as the PoC. run() does not warp.
    uint256 internal constant FORK_TS = 1_660_353_637 + 20 hours;

    /// Same attack, patched book: the 1-wei fill into short 254 reverts, so
    /// updatedAt is not refreshed and the 1,200 zETH is not left unliquidatable.
    function test_patched_exploitBlocked() public {
        vm.warp(FORK_TS);
        Exploit e = new Exploit();
        ShortBook book = e.book();
        Zeth zeth = e.zeth();

        vm.expectRevert(ShortBook.InsufficientCollateral.selector);
        e.run();

        assertEq(zeth.balanceOf(address(book)), 0, "book holds nothing");
        assertEq(book.collateralOf(254), 0, "no last short left open");
        assertEq(zeth.balanceOf(address(e.liq())), 0, "liquidator seized nothing");
        assertEq(zeth.balanceOf(address(e)), 2_400 ether, "attacker keeps the unspent collateral");
        console2.log("run reverted InsufficientCollateral; book zETH", zeth.balanceOf(address(book)));
        console2.log("attacker zETH still", zeth.balanceOf(address(e)));
    }

    /// The dust fill is rejected and the flag clock stays at 11 offset-hours,
    /// so the flagger still seizes the 1,200 zETH.
    function test_patched_rejectedDustFillStillLiquidates() public {
        vm.warp(FORK_TS);
        Exploit e = new Exploit();
        ShortBook book = e.book();
        Zeth zeth = e.zeth();

        vm.startPrank(address(e));
        zeth.approve(address(book), 1_200 ether);
        book.openFlaggedShort(254, 1_200 ether, 1_000 ether);
        uint24 updatedAt = book.updatedAtOf(254);
        assertEq(book.hoursNow() - updatedAt, 11, "inside the flagger window");
        vm.expectRevert(ShortBook.InsufficientCollateral.selector);
        book.createShortRecord(SR.FullyFilled, 0, 1, 0, 0);
        vm.stopPrank();

        assertEq(book.updatedAtOf(254), updatedAt, "flag clock unchanged");
        assertEq(book.collateralOf(254), 1_200 ether, "collateral still on the short");
        assertLt(book.cRatioOf(254), book.PRIMARY_LIQUIDATION_CR(), "still under primary");
        assertGt(book.cRatioOf(254), book.MINIMUM_CR(), "above minimum");
        assertEq(zeth.balanceOf(address(book)), 1_200 ether, "book still custodies the short");

        uint88 seized = e.liq().liquidate(254);
        assertEq(seized, 1_200 ether, "flagger seizes the short");
        assertEq(book.collateralOf(254), 0, "short closed");
        assertEq(zeth.balanceOf(address(e.liq())), 1_200 ether, "liquidator received 1200 zETH");
        assertEq(zeth.balanceOf(address(book)), 0, "book released the collateral");
        console2.log("dust fill reverted; seized zETH wei", seized);
        console2.log("updatedAt stayed", updatedAt);
    }

    /// A merge that brings the flagged short back to primaryLiquidationCR is allowed.
    /// The flag is cleared and updatedAt moves to now; liquidate then reverts
    /// SufficientCollateral. createShortRecord in this reduction only updates the
    /// record, so the 300 zETH top-up is accounting, matching the dust fill's 0 pull.
    function test_patched_healthyMergeClearsFlag() public {
        vm.warp(FORK_TS);
        Exploit e = new Exploit();
        ShortBook book = e.book();
        Zeth zeth = e.zeth();

        vm.startPrank(address(e));
        zeth.approve(address(book), 1_200 ether);
        book.openFlaggedShort(254, 1_200 ether, 1_000 ether);
        uint8 id = book.createShortRecord(SR.FullyFilled, 300 ether, 0, 0, 0);
        vm.stopPrank();

        assertEq(id, 254, "merged into the last record");
        assertEq(book.collateralOf(254), 1_500 ether, "collateral increased");
        assertEq(book.ercDebtOf(254), 1_000 ether, "debt unchanged");
        assertEq(book.cRatioOf(254), book.PRIMARY_LIQUIDATION_CR(), "c-ratio at the primary line");
        assertEq(book.updatedAtOf(254), book.hoursNow(), "clock refreshed only once healthy");
        (,,,,, uint16 flaggerId,) = book.shorts(254);
        assertEq(flaggerId, 0, "flag cleared");

        Liquidator liq = e.liq();
        vm.expectRevert(ShortBook.SufficientCollateral.selector);
        liq.liquidate(254);
        assertEq(book.collateralOf(254), 1_500 ether, "healthy short was not seized");
        assertEq(zeth.balanceOf(address(book)), 1_200 ether, "deposited collateral stays");
        console2.log("healthy c-ratio", book.cRatioOf(254));
        console2.log("updatedAt", book.updatedAtOf(254));
        console2.log("flaggerId", flaggerId);
    }
}
