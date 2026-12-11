// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OstiumVault.receiveAssets, the
// liquidation-fee entrypoint of this model, credits the fee to accRewardsPerToken and updates
// the share price, the reward path (distributeReward) Pashov recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    OstiumVault,
    MiniToken
} from "../patch/src/test/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa.sol";

// Patch verification for finding 65201 (Ostium H-03: the liquidation fee never reaches LPs).
// The control (the fee is stuck on the original code) is the PoC's own test,
// test/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract OstiumLiquidationFeePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant LP = address(0xA11);
    address internal constant LP2 = address(0xA12);
    address internal constant TRADER = address(0xB0B);

    uint256 internal constant SUPPLY = 1_000e6; // 1000 oLP shares
    uint256 internal constant FEE = 3e6; // 3 USDC liquidation fee
    int256 internal constant SEED_PNL = -100e15; // traders in loss, as in the PoC

    function _vault(int256 pnl) internal returns (MiniToken usdc, OstiumVault vault) {
        usdc = new MiniToken("USD Coin", "USDC", 6);
        vault = new OstiumVault(address(usdc));
        vault.mintShares(LP, SUPPLY);
        vault.seedState(pnl, pnl, 0, 0);
        usdc.mint(address(this), FEE);
        usdc.approve(address(vault), FEE);
    }

    /// Same run, patched vault: the 3 USDC fee now lifts the LP's claimable value, so the
    /// run's check that LP value stayed flat fails and no LOCKED-USDC is marked at the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("buggy: LP claimable value must be unchanged"));
        e.run();

        // The run was rolled back: nothing deployed, no denied reward marked.
        assertEq(e.markerAddr(), address(0), "marker never survives");
        assertEq(e.sinkMarkerBalance(), 0, "no LOCKED-USDC at the sink");

        // The same state the run builds (sole LP, traders in loss, fee + settlement):
        // the LP's claimable value rises by the whole fee.
        (MiniToken usdc, OstiumVault vault) = _vault(SEED_PNL);
        uint256 before = vault.convertToAssets(SUPPLY);
        vault.receiveAssets(FEE, TRADER);
        vault.settleSnapshot();
        uint256 afterVal = vault.convertToAssets(SUPPLY);

        assertEq(usdc.balanceOf(address(vault)), FEE, "fee entered the vault");
        assertEq(before, 1_000e6, "LP value before the fee");
        assertEq(afterVal, 1_003e6, "LP value after the fee");
        assertEq(afterVal - before, FEE, "LP receives the full fee");
        console2.log("patched LP value before / after");
        console2.log(before);
        console2.log(afterVal);
    }

    /// The fee is paid at once (no settlement needed), pro rata across LPs, and is no longer
    /// booked as trader PnL: accPnlPerToken, the daily delta and totalClosedPnl are untouched.
    function test_patched_feePaidImmediatelyProRata() public {
        (, OstiumVault vault) = _vault(SEED_PNL);
        vault.mintShares(LP2, SUPPLY); // two LPs with 1000 shares each

        vault.receiveAssets(FEE, TRADER);

        assertEq(vault.convertToAssets(SUPPLY), 1_000e6 + FEE / 2, "each LP gets half, immediately");
        assertEq(vault.accRewardsPerToken(), FEE * 1e18 / (2 * SUPPLY), "credited as reward");
        assertEq(vault.accPnlPerToken(), SEED_PNL, "trader PnL unchanged");
        assertEq(vault.dailyAccPnlDeltaPerToken(), 0, "daily delta unchanged");
        assertEq(vault.totalClosedPnl(), 0, "closed PnL unchanged");
    }

    /// With traders in profit (no clamp), the fee also lands in full, and the result is the
    /// same as distributeReward() of the same amount.
    function test_patched_matchesDistributeRewardWithTradersInProfit() public {
        (, OstiumVault a) = _vault(50e15);
        (, OstiumVault b) = _vault(50e15);
        assertEq(a.convertToAssets(SUPPLY), 950e6, "traders in profit: price below 1");

        a.receiveAssets(FEE, TRADER);
        b.distributeReward(FEE);

        assertEq(a.convertToAssets(SUPPLY), 953e6, "fee raises LP value by 3 USDC");
        assertEq(a.shareToAssetsPrice(), b.shareToAssetsPrice(), "same price as distributeReward");
        assertEq(a.accRewardsPerToken(), b.accRewardsPerToken(), "same reward accumulator");
    }
}
