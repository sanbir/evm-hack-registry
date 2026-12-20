// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationHandler
// aggregates raw realized settlement with unsettled PnL and applies the collateral
// factor once to that net. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an.sol";

// Patch verification for finding 53108 (inconsistent CF on realized vs unrealized).
// The control (the two splits report different margins on the original code) is the
// PoC's own test, test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an_exp.sol.
//
// Run offline: forge test --offline -vv
contract MarginCalcPatchTest is Test {
    address internal constant ALICE = address(0xA11CE);

    /// Same run, patched handler: both splits report margin 90, so the exploit's
    /// check that the margins differ reverts and scenario 1 is not liquidatable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("margins should differ due to bug"));
        e.run();

        // Replay the two economically identical splits on the patched handler.
        AssetService asset = e.assetService();
        PerpService perp = e.perpService();
        LiquidationHandler handler = e.handler();

        asset.adjustCollateral(ALICE, 600 ether);
        perp.setUnrealized(ALICE, -500 ether);
        int256 margin1 = handler.evaluateLiquidation(ALICE);
        bool liq1 = handler.lastWouldLiquidate();

        asset.adjustCollateral(ALICE, -100 ether);
        perp.setUnrealized(ALICE, -400 ether);
        int256 margin2 = handler.evaluateLiquidation(ALICE);
        bool liq2 = handler.lastWouldLiquidate();

        assertEq(margin1, margin2, "identical economics, identical margin");
        assertEq(margin1, 90 ether, "net +100 haircut once at CF 0.9");
        assertFalse(liq1, "scenario 1 is no longer incorrectly liquidatable");
        assertFalse(liq2, "scenario 2 stays safe");
        assertGe(margin1, e.MMR(), "both splits sit above MMR 45");

        console2.log("patched margin scenario1");
        console2.log(margin1);
        console2.log("patched margin scenario2");
        console2.log(margin2);
    }

    /// Honest users still get a coherent liquidation check: positive net is
    /// haircut once, debt is not, and realizing PnL does not change the margin.
    function test_patched_evaluateLiquidationStillWorks() public {
        SettlementToken st = new SettlementToken();
        AssetService asset = new AssetService(address(st));
        PerpService perp = new PerpService();
        LiquidationHandler handler = new LiquidationHandler(asset, perp, address(st), 45 ether);

        // Healthy account: realized 200, unrealized +50. Net 250, CF 0.9 -> 225.
        asset.adjustCollateral(ALICE, 200 ether);
        perp.setUnrealized(ALICE, 50 ether);
        int256 healthy = handler.evaluateLiquidation(ALICE);
        assertEq(healthy, 225 ether, "positive net haircut once");
        assertFalse(handler.lastWouldLiquidate(), "healthy account stays above MMR");

        // Realize the +50 profit: realized 250, unrealized 0. Same margin.
        asset.adjustCollateral(ALICE, 50 ether);
        perp.setUnrealized(ALICE, 0);
        int256 afterRealizeProfit = handler.evaluateLiquidation(ALICE);
        assertEq(afterRealizeProfit, healthy, "realizing profit does not change margin");

        // Underwater account: realized 10, unrealized -20. Net -10, no CF on debt.
        address bob = address(0xB0B);
        asset.adjustCollateral(bob, 10 ether);
        perp.setUnrealized(bob, -20 ether);
        int256 underwater = handler.evaluateLiquidation(bob);
        assertEq(underwater, -10 ether, "negative net is not haircut");
        assertTrue(handler.lastWouldLiquidate(), "underwater account is liquidatable");

        // Realize 5 of Bob's loss: realized 5, unrealized -15. Same margin.
        asset.adjustCollateral(bob, -5 ether);
        perp.setUnrealized(bob, -15 ether);
        int256 afterRealizeLoss = handler.evaluateLiquidation(bob);
        assertEq(afterRealizeLoss, underwater, "realizing a loss does not change margin");
        assertTrue(handler.lastWouldLiquidate(), "still liquidatable after realizing");
    }
}
