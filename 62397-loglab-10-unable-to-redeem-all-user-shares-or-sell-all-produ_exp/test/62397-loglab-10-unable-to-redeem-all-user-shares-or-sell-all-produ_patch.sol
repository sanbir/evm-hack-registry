// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BasisStrategy._adjustPosition
// no longer clamps sizeDeltaInTokens when it is the close-all sentinel type(uint256).max,
// the remediation Hexens gave for LOGLAB-10. Everything else is the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ.sol";

/// Exposes the internal _adjustPosition so the clamp on ordinary sizes can be checked.
contract BasisStrategyHarness is BasisStrategy {
    constructor(Asset _asset, SpotManager _spot, HedgeManager _hedge) BasisStrategy(_asset, _spot, _hedge) {}

    function adjust(uint256 sizeDeltaInTokens, uint256 collateralDeltaAmount) external {
        _adjustPosition(sizeDeltaInTokens, collateralDeltaAmount, false);
    }
}

// Patch verification for finding 62397 (LOGLAB-10, close-all sentinel clamped to decreaseSizeMax).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62397PatchTest is Test {
    /// Same attack, patched strategy: the sentinel survives the clamp, the agent's real
    /// 1,000 fill replaces it, nothing is bought back, and the Exploit's own check that the
    /// sentinel was clamped fails, rolling back the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BasisStrategy strategy = e.strategy();
        Asset asset = e.asset();

        vm.expectRevert(bytes("clamped"));
        e.run();

        assertEq(asset.balanceOf(address(e.spot())), 0, "nothing bought back");
        assertEq(e.short().balanceOf(e.SINK()), 0, "nothing locked");
        assertEq(strategy.assetsReverted(), 0, "no buyback");
        assertEq(strategy.clampedSize(), 0, "run rolled back");

        // The same close without the Exploit's assertions: the redeemer is paid in full.
        strategy.runClose(e.DECREASE_MAX(), e.PROCEEDS());
        emit log_named_decimal_uint("redeemer paid", asset.balanceOf(strategy.redeemerOf()), 18);
        emit log_named_decimal_uint("bought back on spot", asset.balanceOf(address(e.spot())), 18);
        assertEq(strategy.clampedSize(), type(uint256).max, "sentinel kept despite decreaseSizeMax 10,000");
        assertEq(strategy.usedSentinel(), 1, "close-all branch used the agent's fill");
        assertEq(strategy.assetsReverted(), 0, "no buyback");
        assertEq(asset.balanceOf(address(e.spot())), 0, "spot bought nothing");
        assertEq(asset.balanceOf(strategy.redeemerOf()), 1_000 ether, "redeemer got the full 1,000");
        assertEq(strategy.paidToRedeemer(), 1_000 ether, "full pay");
    }

    /// A full redemption with an uncapped decreaseSizeMax behaves exactly as before.
    function test_patched_uncappedFullRedemptionUnchanged() public {
        Asset asset = new Asset();
        SpotManager spot = new SpotManager();
        HedgeManager hedge = new HedgeManager();
        BasisStrategy strategy = new BasisStrategy(asset, spot, hedge);
        strategy.runClose(type(uint256).max, 1_000 ether);
        assertEq(asset.balanceOf(strategy.redeemerOf()), 1_000 ether, "redeemer got 1000");
        assertEq(asset.balanceOf(address(spot)), 0, "spot bought nothing");
        assertEq(strategy.clampedSize(), type(uint256).max, "sentinel kept");
        assertEq(strategy.usedSentinel(), 1, "close-all branch");
    }

    /// Ordinary (non-sentinel) decrease sizes are still clamped to the hedge manager's limits.
    function test_patched_ordinaryDecreaseStillClamped() public {
        Asset asset = new Asset();
        SpotManager spot = new SpotManager();
        HedgeManager hedge = new HedgeManager();
        BasisStrategyHarness strategy = new BasisStrategyHarness(asset, spot, hedge);
        hedge.setBook(1_000 ether, 10_000 ether);

        strategy.adjust(20_000 ether, 5 ether);
        assertEq(strategy.clampedSize(), 10_000 ether, "above max: clamped to decreaseSizeMax");
        assertEq(strategy.recordedMax(), 10_000 ether, "max read from the hedge manager");
        assertEq(strategy.storedCollateral(), 5 ether, "collateral stored");

        strategy.adjust(500 ether, 0);
        assertEq(strategy.clampedSize(), 500 ether, "within limits: unchanged");

        strategy.adjust(type(uint256).max, type(uint256).max);
        assertEq(strategy.clampedSize(), type(uint256).max, "close-all sentinel not clamped");
    }
}
