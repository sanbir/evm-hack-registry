// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollateralManager books
// revenue with Tenbin's shipped _getRevenue, which subtracts a vault loss from
// pendingRevenue (or zeroes it). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {
    Exploit,
    CollateralManager,
    MiniToken,
    MiniVault,
    IERC4626
} from "../patch/src/test/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf.sol";

// Patch verification for finding 64974 (Tenbin CollateralManager: revenue accounting
// ignores losses). The control (the attack succeeds on the original code) is the PoC's
// own test, test/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract RevenueAccountingPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    MiniToken internal collateral;
    MiniVault internal vault;
    CollateralManager internal manager;

    /// Fresh patched manager registered at totalAssets = 100 and holding 1000 of principal.
    /// The test contract deployed it, so it holds COLLECTOR_ROLE (as Exploit does in run()).
    function _deployPatchedManager() internal {
        collateral = new MiniToken("Collateral", "COL");
        vault = new MiniVault();
        manager = new CollateralManager();
        vault.setTotalAssets(100 ether);
        manager.registerCollateral(address(collateral), IERC4626(address(vault)));
        collateral.mint(address(manager), 1000 ether);
    }

    /// Same attack, patched manager: the 20-unit "revenue" withdrawal after the
    /// 120 -> 105 loss reverts, so the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(CollateralManager.ExceedsPendingRevenue.selector);
        e.run();

        // Nothing from the run persists: no payout recorded, no LOST marker at the sink.
        assertEq(e.collectorReceived(), 0, "collector paid nothing");
        assertEq(e.principalDrained(), 0, "no principal drained");
        assertEq(e.sinkMarkerBalance(), 0, "no LOST marker at the sink");
        assertEq(e.managerAddr(), address(0), "run() fully rolled back");

        // The same three steps, one by one, so the victim's balance can be checked.
        _deployPatchedManager();
        vault.setTotalAssets(120 ether);
        manager.withdrawRevenue(address(collateral), 0); // books +20
        assertEq(manager.pendingRevenue(address(collateral)), 20 ether, "gain booked");
        assertEq(manager.lastTotalAssets(address(collateral)), 120 ether, "high-water 120");

        vault.setTotalAssets(105 ether); // loss of 15
        vm.expectRevert(CollateralManager.ExceedsPendingRevenue.selector);
        manager.withdrawRevenue(address(collateral), 20 ether);

        // The manager keeps all of its principal; the collector got nothing.
        assertEq(collateral.balanceOf(address(manager)), 1000 ether, "manager keeps 1000");
        assertEq(collateral.balanceOf(address(this)), 0, "collector got nothing");
    }

    /// Honest flow: after the gain-then-loss only the true net yield (5) is revenue,
    /// and it can still be withdrawn; principal stays at 995.
    function test_patched_netYieldStillWithdrawable() public {
        _deployPatchedManager();
        vault.setTotalAssets(120 ether);
        manager.withdrawRevenue(address(collateral), 0); // pendingRevenue = 20
        vault.setTotalAssets(105 ether);

        manager.withdrawRevenue(address(collateral), 0); // realizes the loss: 20 - 15
        assertEq(manager.pendingRevenue(address(collateral)), 5 ether, "loss subtracted from revenue");
        assertEq(manager.lastTotalAssets(address(collateral)), 105 ether, "checkpoint moved to 105");

        manager.withdrawRevenue(address(collateral), 5 ether);
        assertEq(collateral.balanceOf(address(this)), 5 ether, "collector gets the 5 real yield");
        assertEq(collateral.balanceOf(address(manager)), 995 ether, "principal preserved");
        assertEq(manager.pendingRevenue(address(collateral)), 0, "revenue bucket emptied");
    }

    /// Gains are still revenue: a plain 100 -> 120 gain is withdrawable in full, and a
    /// loss larger than the booked revenue zeroes the bucket instead of underflowing.
    function test_patched_gainsBookedAndLossZeroesRevenue() public {
        _deployPatchedManager();
        vault.setTotalAssets(120 ether);
        manager.withdrawRevenue(address(collateral), 20 ether);
        assertEq(collateral.balanceOf(address(this)), 20 ether, "full gain withdrawn");
        assertEq(manager.pendingRevenue(address(collateral)), 0, "bucket empty after withdrawal");

        vault.setTotalAssets(130 ether); // +10
        manager.withdrawRevenue(address(collateral), 0);
        assertEq(manager.pendingRevenue(address(collateral)), 10 ether, "new gain booked");

        vault.setTotalAssets(100 ether); // -30, more than the 10 booked
        manager.withdrawRevenue(address(collateral), 0);
        assertEq(manager.pendingRevenue(address(collateral)), 0, "loss >= revenue zeroes it");
        vm.expectRevert(CollateralManager.ExceedsPendingRevenue.selector);
        manager.withdrawRevenue(address(collateral), 1);
    }
}
