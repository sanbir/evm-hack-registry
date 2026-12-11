// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationManager.liquidate
// starts discount at config.liqMaxDiscount instead of 0, so currentLTV at or above 1e18 pays
// the max bonus; below 1e18 the formula still replaces it. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro.sol";

// Patch verification for finding 37521 (Cedro LiquidationManager pays a zero bonus above 1e18 LTV).
// The control (the zero bonus on the original code) is the PoC's own test,
// test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37521PatchTest is Test {
    /// Same run, patched manager: the liquidation at 1.2e18 LTV now carries the 0.1e18 max
    /// discount, so the run's check for a zero bonus fails and nothing is liquidated at 0 bonus.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidationManager manager = e.manager();
        Collateral collateral = e.collateral();

        vm.expectRevert(bytes("discount"));
        e.run();

        // The run was rolled back: no zero-bonus seize happened.
        assertEq(collateral.balanceOf(address(e)), 0, "liquidator got nothing at 0 bonus");
        assertEq(collateral.balanceOf(address(manager)), 2000 ether, "manager keeps its collateral");
        assertEq(manager.lastDiscount(), 0, "nothing stored");

        // The same liquidation (1.2e18 LTV, 1000 debt) now pays the bonus.
        vm.prank(address(e));
        uint256 seized = manager.liquidate(e.LTV(), e.DEBT(), address(e));
        assertEq(manager.lastDiscount(), 0.1 ether, "max discount applied");
        assertEq(seized, e.FAIR_SEIZED(), "seizes 1100");
        assertEq(collateral.balanceOf(address(e)), 1100 ether, "liquidator receives the 100 bonus");
        console2.log("patched seize at 1.2e18 LTV");
        console2.log(seized);
    }

    /// Below 1e18 LTV the discount formula and its cap are unchanged, and exactly 1e18 LTV
    /// (the new branch's boundary) gets the max discount.
    function test_patched_discountCurveStillWorks() public {
        Collateral collateral = new Collateral();
        LiquidationManager manager = new LiquidationManager(collateral, 0.1 ether);
        collateral.mint(address(manager), 10_000 ether);

        // 0.95e18 LTV: 1e36 / 0.95e18 - 0.999e18 = 53_631_578_947_368_421 (5.36 percent), under the cap.
        uint256 seized = manager.liquidate(0.95 ether, 1000 ether, address(this));
        uint256 ltv = 0.95 ether;
        uint256 expected = 1e36 / ltv - 999000000000000000;
        assertEq(expected, 53_631_578_947_368_421, "5.36 percent");
        assertEq(manager.lastDiscount(), expected, "formula below 1e18");
        assertEq(seized, 1000 ether * (1e18 + expected) / 1e18, "seize uses the formula");

        // 0.5e18 LTV: the formula gives 1.001e18, capped at 0.1e18.
        seized = manager.liquidate(0.5 ether, 1000 ether, address(this));
        assertEq(manager.lastDiscount(), 0.1 ether, "cap below 1e18");
        assertEq(seized, 1100 ether, "capped seize");

        // Exactly 1e18 LTV: the vulnerable code paid 0 here too; the patch pays the cap.
        seized = manager.liquidate(1 ether, 1000 ether, address(this));
        assertEq(manager.lastDiscount(), 0.1 ether, "max discount at 1e18");
        assertEq(seized, 1100 ether, "seize at 1e18");

        uint256 total = 1000 ether * (1e18 + expected) / 1e18 + 1100 ether + 1100 ether;
        assertEq(collateral.balanceOf(address(this)), total, "liquidator balance");
        assertEq(collateral.balanceOf(address(manager)), 10_000 ether - total, "manager balance");
    }
}
