// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter.killGauge no longer
// zeroes claimable[_gauge], and Voter.distribute pays a gauge only while it is alive.
// Rewards a gauge accrued before it was killed are kept and paid out once it is revived.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.sol";

// Patch verification for finding 58153 (KittenSwap H-02, killGauge destroys accrued rewards).
// The control (the rewards are lost on the original code) is the PoC's own test,
// test/58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58153PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Voter: gauge A keeps its 100e18 through kill + revive and is paid
    /// on distribute, so the run's check that A received nothing fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        BaseToken base = e.base();

        vm.expectRevert(bytes("gauge A unexpectedly received rewards"));
        e.run();

        // The run was rolled back: no loss marker, nothing stranded.
        assertEq(base.balanceOf(SINK), 0, "no loss marked");

        // Replay the same sequence step by step against the patched Voter and check the harm
        // itself: gauge A receives its full share and nothing is left stranded in the Voter.
        address gaugeA = e.gaugeA();
        address gaugeB = e.gaugeB();
        base.mint(address(this), 200 ether);
        base.approve(address(voter), type(uint256).max);
        voter.notifyRewardAmount(200 ether); // same 200e18 the Exploit notifies

        address[] memory gs = new address[](2);
        gs[0] = gaugeA;
        gs[1] = gaugeB;
        voter.updateFor(gs);
        assertEq(voter.claimable(gaugeA), 100 ether, "A accrued 100e18");

        vm.prank(address(e)); // the Exploit deployed the Voter: it is the emergencyCouncil
        voter.killGauge(gaugeA);
        assertEq(voter.claimable(gaugeA), 100 ether, "kill keeps A's accrued rewards");

        vm.prank(address(e));
        voter.reviveGauge(gaugeA);
        voter.distribute(gaugeA);
        voter.distribute(gaugeB);

        emit log_named_uint("gauge A received after kill+revive", base.balanceOf(gaugeA));
        emit log_named_uint("gauge B received (control)", base.balanceOf(gaugeB));
        emit log_named_uint("left in Voter", base.balanceOf(address(voter)));

        assertEq(base.balanceOf(gaugeA), 100 ether, "revived gauge A receives its full share");
        assertEq(base.balanceOf(gaugeB), 100 ether, "gauge B receives its share");
        assertEq(base.balanceOf(address(voter)), 0, "nothing stranded in the Voter");
        assertEq(voter.claimable(gaugeA), 0, "A settled");
    }

    /// Killing still stops payouts: a dead gauge is not paid while it is dead, its accrued
    /// rewards stay booked to it, and an alive gauge is distributed to as before.
    function test_patched_killedGaugeNotPaidUntilRevived() public {
        BaseToken base = new BaseToken();
        Voter voter = new Voter(address(base)); // this test is governor + emergencyCouncil
        address gaugeA = voter.setupGauge(address(0xA0), 100 ether);
        address gaugeB = voter.setupGauge(address(0xB0), 100 ether);

        base.mint(address(this), 200 ether);
        base.approve(address(voter), type(uint256).max);
        voter.notifyRewardAmount(200 ether);

        address[] memory gs = new address[](2);
        gs[0] = gaugeA;
        gs[1] = gaugeB;
        voter.updateFor(gs);

        voter.killGauge(gaugeA);
        assertFalse(voter.isAlive(gaugeA), "A is dead");

        // While dead: distribute pays A nothing, its 100e18 stays booked and held by the Voter.
        voter.distribute(gaugeA);
        assertEq(base.balanceOf(gaugeA), 0, "dead gauge not paid");
        assertEq(voter.claimable(gaugeA), 100 ether, "accrued rewards kept");

        // Alive gauge B is distributed to normally.
        voter.distribute(gaugeB);
        assertEq(base.balanceOf(gaugeB), 100 ether, "alive gauge paid");
        assertEq(voter.claimable(gaugeB), 0, "B settled");
        assertEq(base.balanceOf(address(voter)), 100 ether, "A's share held for it");

        // Kill / revive guards are unchanged.
        vm.expectRevert(bytes("gauge already dead"));
        voter.killGauge(gaugeA);
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("not emergency council"));
        voter.reviveGauge(gaugeA);

        // After revival the kept rewards are paid out.
        voter.reviveGauge(gaugeA);
        voter.distribute(gaugeA);
        assertEq(base.balanceOf(gaugeA), 100 ether, "revived gauge paid its kept rewards");
        assertEq(base.balanceOf(address(voter)), 0, "Voter fully distributed");
    }
}
