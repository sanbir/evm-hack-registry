// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GaugeRewardsDistributor
// records the cycle in which each gauge was paid, and _recalculateAllocations splits
// what is left only among the gauges not yet paid in this cycle. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66356-h-15-malicious-users-can-distribute-more-rewards-to-the-same.sol";

// Patch verification for finding 66356 (Pashov H-15, Regnum Aurum: the same gauge is
// paid twice in one reward cycle). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/66356-h-15-malicious-users-can-distribute-more-rewards-to-the-same_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66356PatchTest is Test {
    /// Same attack, patched distributor: the second distributeRewards for gauge A
    /// recalculates, but A is skipped as already paid, so A gets nothing more and B
    /// keeps its full 50. The PoC's own require(A == 75) then reverts the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        GaugeRewardsDistributor distributor = e.distributor();

        vm.expectRevert(bytes("A got 75"));
        e.run();

        // The attack reverted as a whole; replay its calls here to assert the
        // per-gauge outcome of the same sequence on the patched code.
        token.mint(address(distributor), 100 ether);
        distributor.addGauge(address(e.gaugeA()));
        distributor.addGauge(address(e.gaugeB()));
        distributor.distributeRewards(address(e.gaugeA()), address(token));
        distributor.distributeRewards(address(e.gaugeA()), address(token)); // the repeat call
        distributor.distributeRewards(address(e.gaugeB()), address(token));

        assertEq(token.balanceOf(address(e.gaugeA())), 50 ether, "A paid once: its fair 50");
        assertEq(token.balanceOf(address(e.gaugeB())), 50 ether, "B keeps its full 50");
        assertEq(token.balanceOf(address(distributor)), 0, "cycle fully distributed");
        assertEq(distributor.pendingAllocations(address(token), address(e.gaugeA())), 0, "A not re-armed");
    }

    /// Honest flow: each gauge is paid its half once per cycle, repeat calls pay
    /// nothing, and a new cycle (after 7 days) pays both gauges again.
    function test_patched_eachGaugePaidOncePerCycle() public {
        (RewardToken token, BaseGauge gaugeA, BaseGauge gaugeB, GaugeRewardsDistributor distributor) = _deploy();

        // Cycle 1: 100 RAAC split 50 / 50.
        token.mint(address(distributor), 100 ether);
        distributor.distributeRewards(address(gaugeB), address(token));
        assertEq(token.balanceOf(address(gaugeB)), 50 ether, "B paid 50");
        distributor.distributeRewards(address(gaugeB), address(token)); // repeat: nothing more
        assertEq(token.balanceOf(address(gaugeB)), 50 ether, "B not paid twice");
        assertEq(distributor.pendingAllocations(address(token), address(gaugeA)), 50 ether, "A's claim untouched");
        distributor.distributeRewards(address(gaugeA), address(token));
        assertEq(token.balanceOf(address(gaugeA)), 50 ether, "A paid 50");
        assertEq(token.balanceOf(address(distributor)), 0, "cycle 1 fully paid");

        // Cycle 2: a new 60 RAAC after the cycle ends is split 30 / 30.
        vm.warp(block.timestamp + 7 days);
        token.mint(address(distributor), 60 ether);
        distributor.distributeRewards(address(gaugeA), address(token));
        distributor.distributeRewards(address(gaugeB), address(token));
        assertEq(token.balanceOf(address(gaugeA)), 80 ether, "A paid 30 in cycle 2");
        assertEq(token.balanceOf(address(gaugeB)), 80 ether, "B paid 30 in cycle 2");
        assertEq(token.balanceOf(address(distributor)), 0, "cycle 2 fully paid");
    }

    /// The recalculation can also be triggered by a different gauge with a zero claim
    /// (here a gauge registered after the cycle started). It must not re-arm a gauge
    /// that was already paid: on the original code this sets A's claim back to 25.
    function test_patched_recalcByAnotherGaugeDoesNotRearmPaidGauge() public {
        (RewardToken token, BaseGauge gaugeA, BaseGauge gaugeB, GaugeRewardsDistributor distributor) = _deploy();
        token.mint(address(distributor), 100 ether);
        distributor.distributeRewards(address(gaugeA), address(token)); // starts cycle, pays A 50

        BaseGauge gaugeC = new BaseGauge();
        distributor.addGauge(address(gaugeC));
        distributor.distributeRewards(address(gaugeC), address(token)); // zero claim -> recalculation

        assertEq(distributor.pendingAllocations(address(token), address(gaugeA)), 0, "paid A gets no new claim");
        assertEq(distributor.pendingAllocations(address(token), address(gaugeB)), 50 ether, "B keeps 50");
        distributor.distributeRewards(address(gaugeA), address(token));
        distributor.distributeRewards(address(gaugeB), address(token));
        assertEq(token.balanceOf(address(gaugeA)), 50 ether, "A paid once");
        assertEq(token.balanceOf(address(gaugeB)), 50 ether, "B paid 50");
    }

    function _deploy()
        internal
        returns (RewardToken token, BaseGauge gaugeA, BaseGauge gaugeB, GaugeRewardsDistributor distributor)
    {
        token = new RewardToken();
        gaugeA = new BaseGauge();
        gaugeB = new BaseGauge();
        distributor = new GaugeRewardsDistributor(token);
        distributor.addGauge(address(gaugeA));
        distributor.addGauge(address(gaugeB));
    }
}
