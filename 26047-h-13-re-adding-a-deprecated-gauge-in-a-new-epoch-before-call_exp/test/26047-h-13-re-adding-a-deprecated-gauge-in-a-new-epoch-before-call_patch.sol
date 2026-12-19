// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: addGauge/removeGauge revert with RewardsNotQueued until this
// cycle's rewards are queued (Maia BaseV2GaugeManager.rewardsAreQueuedForThisCycle).
// The control is the original test, test_readdedGauge_bricks_whale_rewards.
import "../patch/src/test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.sol";

contract MaiaGaugeReAddPatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();

        vm.expectRevert(ERC20Gauges.RewardsNotQueued.selector);
        exp.run();

        // The re-add reverts the whole run, so cycle-3 never queues or pays.
        // Both gauges keep the constructor weights and the reward token was never minted.
        assertEq(exp.gaugeToken().totalWeight(), 4e18, "total weight unchanged");
        assertEq(exp.gaugeToken().getGaugeWeight(address(exp.gauge1())), 1e18, "small weight preserved");
        assertEq(exp.gaugeToken().getGaugeWeight(address(exp.gauge2())), 3e18, "whale weight preserved");
        assertEq(exp.rewardToken().balanceOf(address(exp.flywheel())), 0, "no rewards minted");
        assertEq(exp.rewardToken().balanceOf(address(exp.gauge2())), 0, "whale received nothing");
        assertEq(exp.whaleQueuedCycle3(), 0, "whale was not booked an over-allocation");
        assertFalse(exp.whaleBricked(), "whale claim was not frozen");
    }

    /// Re-adding after queueRewardsForCycle is allowed. The re-added gauge misses the
    /// cycle that was already queued, then both gauges split the next cycle 25/75.
    function test_patched_readdAfterQueuePaysBothGauges() public {
        Exploit exp = new Exploit();
        ERC20Gauges g = exp.gaugeToken();
        FlywheelGaugeRewards fw = exp.flywheel();
        Gauge g1 = exp.gauge1();
        Gauge g2 = exp.gauge2();

        g.advanceCycle();
        fw.queueRewardsForCycle();
        assertEq(g1.collect(fw), 25 ether, "cycle 1 small");
        assertEq(g2.collect(fw), 75 ether, "cycle 1 whale");

        g.removeGauge(address(g1));

        g.advanceCycle();
        fw.queueRewardsForCycle();
        assertEq(g2.collect(fw), 100 ether, "cycle 2 whale takes the whole pool");

        // Same ordering as the attack: new cycle, re-add before queue. Now it reverts.
        g.advanceCycle();
        vm.expectRevert(ERC20Gauges.RewardsNotQueued.selector);
        g.addGauge(address(g1));
        assertEq(g.calculateGaugeAllocation(address(g1), exp.REWARDS()), 0, "small gauge still deprecated");

        fw.queueRewardsForCycle();
        g.addGauge(address(g1));
        assertEq(g2.collect(fw), 100 ether, "cycle 3 whale still paid in full");
        assertEq(g1.collect(fw), 0, "re-add does not take this cycle's rewards");

        g.advanceCycle();
        fw.queueRewardsForCycle();
        uint256 small = g1.collect(fw);
        uint256 whale = g2.collect(fw);
        emit log_named_uint("cycle-4 small gauge", small);
        emit log_named_uint("cycle-4 whale gauge", whale);
        assertEq(small, 25 ether, "cycle 4 small");
        assertEq(whale, 75 ether, "cycle 4 whale");
        assertEq(small + whale, exp.REWARDS(), "cycle 4 pays the pool exactly");
        assertEq(exp.rewardToken().balanceOf(address(fw)), 0, "nothing left stuck in the flywheel");
    }
}
