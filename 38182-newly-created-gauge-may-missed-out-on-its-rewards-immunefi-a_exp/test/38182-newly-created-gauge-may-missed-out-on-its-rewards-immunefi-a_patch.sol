// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter._distribute()
// calls _updateFor(_gauge) BEFORE it reads claimable[_gauge] into `_claimable`,
// so the share accrued up to the current global index is paid on the same call.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/38182-newly-created-gauge-may-missed-out-on-its-rewards-immunefi-a.sol";

// Patch verification for finding 38182 (Alchemix: newly created gauge may miss
// out on its rewards). The control (the first distribute pays nothing on the
// original code) is the PoC's own test,
// test/38182-newly-created-gauge-may-missed-out-on-its-rewards-immunefi-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract NewGaugeFirstDistributePatchTest is Test {
    address constant POOL = address(0xF00D);
    uint256 constant REWARD = 100_000 ether;
    uint256 constant WEIGHT = 5000;

    /// Same run, patched Voter. run() requires the first distribute() to pay the
    /// gauge nothing; with the fix it pays the full 100,000 ALCX share, so that
    /// require fails and the run reverts. Then the same steps are replayed
    /// directly to show the harm is gone: the first distribute pays everything.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockALCX alcx = exploit.alcx();
        Voter voter = exploit.voter();

        vm.expectRevert(bytes("harm not demonstrated: gauge should receive nothing on its first distribute"));
        exploit.run();

        // Same steps as run(), on the same patched Voter.
        vm.startPrank(address(exploit));
        address gauge = voter.createGauge(POOL);
        voter.vote(gauge, POOL, WEIGHT);
        voter.notifyRewardAmount(REWARD, WEIGHT);
        assertEq(voter.supplyIndex(gauge), 0, "gauge has never synced before its first distribute");

        voter.distribute(gauge);
        vm.stopPrank();

        emit log_named_decimal_uint("pool ALCX after FIRST distribute", alcx.balanceOf(POOL), 18);
        assertEq(alcx.balanceOf(POOL), REWARD, "first distribute pays the new gauge its full share");
        assertEq(Gauge(gauge).totalNotified(), REWARD, "gauge notified the full share");
        assertEq(voter.claimable(gauge), 0, "nothing left pending for a later distribute");

        // A second distribute with no new rewards pays nothing more (no double pay).
        voter.distribute(gauge);
        assertEq(alcx.balanceOf(POOL), REWARD, "second distribute adds nothing");
    }

    /// Ongoing epochs: each distribute pays exactly the rewards notified since the
    /// previous one, split by weight between two gauges, with no lag and no double pay.
    function test_patched_distributePaysEachEpochOnTime() public {
        MockALCX alcx = new MockALCX();
        Voter voter = new Voter(alcx);
        address poolA = address(0xA11CE);
        address poolB = address(0xB0B);
        address gaugeA = voter.createGauge(poolA);
        address gaugeB = voter.createGauge(poolB);
        voter.vote(gaugeA, poolA, 3000);
        voter.vote(gaugeB, poolB, 1000);

        // Epoch 1: 4000 ALCX over total weight 4000 -> A 3000, B 1000.
        voter.notifyRewardAmount(4000 ether, 4000);
        voter.distribute(gaugeA);
        voter.distribute(gaugeB);
        assertEq(alcx.balanceOf(poolA), 3000 ether, "A paid its epoch-1 share on the first distribute");
        assertEq(alcx.balanceOf(poolB), 1000 ether, "B paid its epoch-1 share on the first distribute");

        // Epoch 2: 8000 ALCX -> A +6000, B +2000.
        voter.notifyRewardAmount(8000 ether, 4000);
        voter.distribute(gaugeA);
        voter.distribute(gaugeB);
        assertEq(alcx.balanceOf(poolA), 9000 ether, "A paid epoch 2 in epoch 2");
        assertEq(alcx.balanceOf(poolB), 3000 ether, "B paid epoch 2 in epoch 2");
        assertEq(voter.claimable(gaugeA), 0, "nothing pending for A");
        assertEq(voter.claimable(gaugeB), 0, "nothing pending for B");
    }

    /// A gauge synced outside distribute() (updateFor) is still paid exactly once.
    function test_patched_preSyncedGaugePaidOnce() public {
        MockALCX alcx = new MockALCX();
        Voter voter = new Voter(alcx);
        address pool = address(0xBEEF);
        address gauge = voter.createGauge(pool);
        voter.vote(gauge, pool, 100);
        voter.notifyRewardAmount(1000 ether, 100);

        voter.updateFor(gauge);
        assertEq(voter.claimable(gauge), 1000 ether, "external sync accrues the share");

        voter.distribute(gauge);
        assertEq(alcx.balanceOf(pool), 1000 ether, "paid once on distribute");
        voter.distribute(gauge);
        assertEq(alcx.balanceOf(pool), 1000 ether, "not paid twice");
    }
}
