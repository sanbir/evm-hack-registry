// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Engine.liquidate() mints a
// positive unrealized PnL as USDZ and credits it to the account before it deducts the
// maintenance margin, as the audit recommends for Zaros LiquidationBranch.liquidateAccounts.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc.sol";

// Patch verification for finding 37975 (positive PnL lost on liquidation).
// The control (the PnL is lost on the original code) is the PoC's own test,
// test/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37975PatchTest is Test {
    address internal constant USER = 0x2222222222222222222222222222222222222222;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Engine: the liquidation no longer empties the account for 900,
    /// so the run's check that the collateral was wiped reverts and nothing is marked lost.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("collateral wiped"));
        e.run();
        // run() reverted as a whole: no LOST-PNL was marked.
        assertEq(address(e.marker()), address(0), "run rolled back");

        // The same liquidation, step by step, on the patched Engine.
        USDZ usdz = new USDZ();
        Engine engine = new Engine(usdz);
        usdz.mint(address(engine), 900 ether);
        engine.seed(USER, 900 ether, int256(300 ether), 1100 ether);
        engine.liquidate(USER);
        assertEq(engine.lastTake(), 1100 ether, "full maintenance deducted");
        assertEq(usdz.balanceOf(address(this)), 1100 ether, "liquidator receives 1100, not 900");
        assertEq(engine.collateral(USER), 100 ether, "account keeps 100, not 0");
        assertEq(engine.unrealizedPnl(USER), 0, "pnl realized, not discarded");
        assertEq(usdz.balanceOf(address(engine)), 100 ether, "engine still backs the 100 left");
    }

    /// Without positive PnL the patched liquidation behaves as before: an account whose
    /// collateral is below maintenance pays what it has, and the backing stays consistent.
    /// With a PnL that covers more than the shortfall, the account keeps the surplus.
    function test_patched_liquidationPaysMaintenanceAndKeepsSurplus() public {
        USDZ usdz = new USDZ();
        Engine engine = new Engine(usdz);
        address liquidator = address(0xBEEF);
        address other = address(0xCAFE);

        // 500 collateral, +100 PnL, 1000 maintenance: 600 total, all of it is taken.
        usdz.mint(address(engine), 500 ether);
        engine.seed(other, 500 ether, int256(100 ether), 1000 ether);
        vm.prank(liquidator);
        engine.liquidate(other);
        assertEq(usdz.balanceOf(liquidator), 600 ether, "short account pays collateral + pnl");
        assertEq(engine.collateral(other), 0, "short account emptied");
        assertEq(usdz.balanceOf(address(engine)), 0, "no unbacked USDZ left");

        // 900 collateral, +300 PnL, 1000 maintenance: 1000 taken, 200 stays.
        usdz.mint(address(engine), 900 ether);
        engine.seed(USER, 900 ether, int256(300 ether), 1000 ether);
        vm.prank(liquidator);
        engine.liquidate(USER);
        assertEq(usdz.balanceOf(liquidator), 1600 ether, "second liquidation pays 1000");
        assertEq(engine.collateral(USER), 200 ether, "surplus stays with the account");
        assertEq(usdz.balanceOf(address(engine)), 200 ether, "engine backs the surplus");

        // A healthy account (collateral already covers maintenance) cannot be liquidated.
        engine.seed(USER, 1000 ether, int256(1 ether), 1000 ether);
        vm.expectRevert(bytes("healthy"));
        engine.liquidate(USER);
    }
}
