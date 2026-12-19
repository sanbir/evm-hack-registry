// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidityPool.liquidate
// returns without calling _hedge or booking hedge fees, the mitigation in Code4rena
// H-02. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.sol";

// Patch verification for finding 20225 (hedging during liquidation over-hedges the pool).
// The control (the over-hedge happens on the original code) is the PoC's own test,
// test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn_exp.sol.
//
// Run offline: forge test --offline -vv
contract PolynomialLiquidationHedgePatchTest is Test {
    address internal constant FEE_SINK = address(0xFEE);

    /// Same run, patched pool: liquidation no longer opens a hedge or pays HEDGE_FEE,
    /// so Exploit.run's over-hedge check reverts and the treasury is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidityPool pool = e.pool();
        MockERC20 feeToken = e.feeToken();
        ShortToken shortToken = e.shortToken();

        uint256 treasuryBefore = feeToken.balanceOf(address(pool));
        uint256 sinkBefore = feeToken.balanceOf(FEE_SINK);
        int256 hedgeBefore = pool.hedgePosition();
        int256 fundsBefore = pool.usedFunds();
        uint256 shortsBefore = shortToken.totalShorts();
        assertEq(treasuryBefore, 1000e18, "setup treasury");
        assertEq(hedgeBefore, 0, "setup hedge");
        assertEq(shortsBefore, e.SHORT_AMT(), "setup short");

        vm.expectRevert(bytes("over-hedged"));
        e.run();

        // The revert rolls the liquidation back. The pool keeps its treasury,
        // the hedge book stays flat, and the short inventory is unchanged.
        assertEq(pool.hedgePosition(), hedgeBefore, "hedge unchanged");
        assertEq(pool.usedFunds(), fundsBefore, "no fees booked");
        assertEq(feeToken.balanceOf(address(pool)), treasuryBefore, "treasury intact");
        assertEq(feeToken.balanceOf(FEE_SINK), sinkBefore, "sink got nothing");
        assertEq(shortToken.totalShorts(), shortsBefore, "short rolled back");
        assertEq(e.powerPerp().balanceOf(address(e)), e.DEBT_REPAYING(), "powerPerp unburned");
        console2.log("patched treasury", feeToken.balanceOf(address(pool)));
        console2.log("patched sink", feeToken.balanceOf(FEE_SINK));
    }

    /// An honest liquidation still reduces the short and burns powerPerp, and it
    /// does not move the hedge book or pay HEDGE_FEE. A full close and a later
    /// open still work. The pool hook still rejects callers other than Exchange.
    function test_patched_liquidationSettlesWithoutHedge() public {
        Exploit e = new Exploit();
        LiquidityPool pool = e.pool();
        MockERC20 feeToken = e.feeToken();
        MockERC20 powerPerp = e.powerPerp();
        Exchange exchange = e.exchange();
        ShortToken shortToken = e.shortToken();

        // The liquidator (this test) must hold the powerPerp that Exchange burns.
        powerPerp.mint(address(this), e.SHORT_AMT());
        uint256 treasuryBefore = feeToken.balanceOf(address(pool));
        assertEq(treasuryBefore, 1000e18, "setup treasury");

        exchange.liquidate(1, e.DEBT_REPAYING());

        (, uint256 shortAfter,) = shortToken.shortPositions(1);
        assertEq(shortAfter, e.SHORT_AMT() - e.DEBT_REPAYING(), "partial short");
        assertEq(shortToken.totalShorts(), e.SHORT_AMT() - e.DEBT_REPAYING(), "partial total");
        assertEq(powerPerp.balanceOf(address(this)), e.SHORT_AMT() - e.DEBT_REPAYING(), "partial burn");
        assertEq(pool.hedgePosition(), 0, "no hedge on partial");
        assertEq(pool.usedFunds(), 0, "no fee booked on partial");
        assertEq(feeToken.balanceOf(address(pool)), treasuryBefore, "treasury after partial");
        assertEq(feeToken.balanceOf(FEE_SINK), 0, "sink after partial");

        exchange.liquidate(1, e.SHORT_AMT() - e.DEBT_REPAYING());

        assertEq(shortToken.totalShorts(), 0, "short closed");
        assertEq(powerPerp.balanceOf(address(this)), 0, "powerPerp burned");
        assertEq(pool.hedgePosition(), 0, "no hedge on full close");
        assertEq(pool.usedFunds(), 0, "no fee booked on full close");
        assertEq(feeToken.balanceOf(address(pool)), treasuryBefore, "treasury intact");
        assertEq(feeToken.balanceOf(FEE_SINK), 0, "sink empty");

        uint256 id = exchange.openShort(address(0xB0B), 50e18, 100e18);
        assertEq(id, 1, "reopened");
        assertEq(shortToken.totalShorts(), 50e18, "new short");
        assertEq(pool.hedgePosition(), 0, "open leaves the book");
        assertEq(feeToken.balanceOf(address(pool)), treasuryBefore, "open leaves the treasury");

        vm.expectRevert(bytes("ONLY_EX"));
        pool.liquidate(1);

        console2.log("settled shorts left", shortToken.totalShorts());
        console2.log("treasury", feeToken.balanceOf(address(pool)));
    }
}
