// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CurveConvex2Token gets the
// claim path of Notional's CurveRewardManager (notional-exponent PR #28). exit() claims the
// gauge rewards after unstaking, and claimRewardTokens() claims them while staked. The
// verbatim _unstakeLpTokens, the gauge double, the Exploit and its run are unchanged.
import "../patch/src/test/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non.sol";

// Patch verification for finding 63525 (Notional v4, MixBytes): CRV accrued in a pure Curve
// gauge position is never delivered on unstake and has no claim path.
// The control (the rewards stay stranded on the original code) is the PoC's own test,
// test/63525-inability-to-claim-rewards-from-the-curve-gauge-mixbytes-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63525PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant STAKE = 100 ether;
    uint256 internal constant REWARD = 1000 ether;

    /// Same run, patched strategy: exit() now delivers the 1000 CRV, so the run's check that
    /// the strategy received 0 CRV fails and nothing is marked as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CurveConvex2Token strategy = CurveConvex2Token(e.strategyAddr());
        CurveGauge gauge = CurveGauge(e.gaugeAddr());
        MiniToken crv = MiniToken(e.crvAddr());
        MiniToken marker = MiniToken(e.markerAddr());

        vm.expectRevert(bytes("buggy path delivered rewards"));
        e.run();

        // The run was rolled back: no LOCKED-CRV marked, no CRV stranded in the gauge.
        assertEq(marker.balanceOf(SINK), 0, "nothing marked as locked");
        assertEq(e.sinkMarkerBalance(), 0, "sink marker getter");
        assertEq(crv.balanceOf(address(gauge)), 0, "no CRV stranded in the gauge");

        // The same deposit -> accrue -> unstake cycle on the patched strategy delivers the CRV.
        MiniToken lp = MiniToken(gauge.lpToken());
        lp.mint(address(strategy), STAKE);
        strategy.enter(STAKE);
        gauge.accrueReward(address(strategy), REWARD);
        strategy.exit(STAKE);

        assertEq(crv.balanceOf(address(strategy)), REWARD, "strategy received the 1000 CRV");
        assertEq(crv.balanceOf(address(gauge)), 0, "gauge keeps no CRV");
        assertEq(gauge.claimableReward(address(strategy)), 0, "nothing left to claim");
        assertEq(lp.balanceOf(address(strategy)), STAKE, "LP returned");
        console2.log("patched: CRV delivered on exit");
        console2.log(crv.balanceOf(address(strategy)));
    }

    /// The patched strategy still stakes and unstakes LP as before, can claim while staked,
    /// and a partial exit returns exactly the LP asked for plus the rewards accrued so far.
    function test_patched_stakeClaimAndExitStillWork() public {
        MiniToken lp = new MiniToken("Curve.fi LP", "crvLP");
        MiniToken crv = new MiniToken("Curve DAO Token", "CRV");
        CurveGauge gauge = new CurveGauge(address(lp), address(crv));
        CurveConvex2Token strategy = new CurveConvex2Token(address(gauge), address(0), address(lp));

        lp.mint(address(strategy), STAKE);
        strategy.enter(STAKE);
        assertEq(gauge.balanceOf(address(strategy)), STAKE, "LP staked in the gauge");
        assertEq(lp.balanceOf(address(strategy)), 0, "no idle LP");

        // Claim while staked: rewards arrive, the stake is untouched.
        gauge.accrueReward(address(strategy), 400 ether);
        strategy.claimRewardTokens();
        assertEq(crv.balanceOf(address(strategy)), 400 ether, "claimed while staked");
        assertEq(gauge.balanceOf(address(strategy)), STAKE, "stake untouched by the claim");

        // Partial exit: 40 LP back, the 600 CRV accrued since the claim delivered.
        gauge.accrueReward(address(strategy), 600 ether);
        strategy.exit(40 ether);
        assertEq(lp.balanceOf(address(strategy)), 40 ether, "40 LP returned");
        assertEq(gauge.balanceOf(address(strategy)), 60 ether, "60 LP still staked");
        assertEq(crv.balanceOf(address(strategy)), REWARD, "all 1000 CRV delivered");

        // Full exit with nothing accrued: claiming zero is harmless.
        strategy.exit(60 ether);
        assertEq(lp.balanceOf(address(strategy)), STAKE, "all LP returned");
        assertEq(gauge.balanceOf(address(strategy)), 0, "nothing staked");
        assertEq(crv.balanceOf(address(strategy)), REWARD, "no double payout");
        assertEq(crv.balanceOf(address(gauge)), 0, "gauge holds no CRV");
    }
}
