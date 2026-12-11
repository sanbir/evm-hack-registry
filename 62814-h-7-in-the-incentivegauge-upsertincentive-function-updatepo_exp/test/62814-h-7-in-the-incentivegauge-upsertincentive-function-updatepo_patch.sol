// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Gauge._upsertIncentive calls
// _updatePool() before it writes the new schedule, whether or not rewardRate is 0, the fix
// BMX shipped in morphex-labs/deli-swap-contracts PR #21. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62814-h-7-in-the-incentivegauge-upsertincentive-function-updatepo.sol";

// Patch verification for finding 62814 (IncentiveGauge zero-rate upsert skips the pool checkpoint).
// The control (the staker is overpaid on the original code) is the PoC's own test,
// test/62814-h-7-in-the-incentivegauge-upsertincentive-function-updatepo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62814PatchTest is Test {
    uint256 internal constant TS = 1_700_000_000;
    uint256 internal constant BUDGET = 7 days * 1 ether; // one week at 1 RWD per second

    /// Same run, patched gauge: the upsert checkpoints the pool while the rate is still 0,
    /// so the same-block claim streams nothing and the exploit's check that it was paid
    /// 86,400 RWD fails.
    function test_patched_exploitBlocked() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        Token reward = e.reward();
        Gauge gauge = e.gauge();

        vm.expectRevert(bytes("paid"));
        e.run();

        // The run was rolled back: no RWD reached the staker.
        assertEq(reward.balanceOf(address(e)), 0, "staker got nothing");
        assertEq(gauge.paid(), 0, "nothing paid");

        // Replay the exploit's steps one by one (same stale checkpoint, same budget, same
        // same-block claim) to show the state the patched gauge ends in.
        gauge.seed(address(e), uint64(TS - 1 days));
        reward.mint(address(gauge), BUDGET);
        gauge.upsertIncentive(BUDGET);
        assertEq(gauge.poolLast(), TS, "upsert moved the checkpoint to now");
        gauge.claim();

        assertEq(gauge.paid(), 0, "same-block claim streams 0");
        assertEq(reward.balanceOf(address(e)), 0, "staker paid 0, not 86,400 RWD");
        assertEq(reward.balanceOf(address(gauge)), BUDGET, "gauge keeps the full week budget");
        (,,, uint128 remaining) = gauge.incentive();
        assertEq(remaining, BUDGET, "remaining is the full budget");
        console2.log("patched paid (wei)", gauge.paid());
        console2.log("patched gauge balance (wei)", reward.balanceOf(address(gauge)));
    }

    /// A schedule that starts from a zero rate after an idle gap streams from its own start:
    /// one hour later the staker is paid one hour of rewards, not the gap plus the hour.
    function test_patched_newScheduleStreamsFromItsStart() public {
        vm.warp(TS);
        Token reward = new Token();
        Gauge gauge = new Gauge(reward);
        gauge.seed(address(this), uint64(TS - 1 days));
        reward.mint(address(gauge), BUDGET);

        uint128 rate = gauge.upsertIncentive(BUDGET);
        assertEq(rate, 1 ether, "1 RWD per second");

        vm.warp(TS + 1 hours);
        gauge.claim();
        assertEq(gauge.paid(), 3_600 ether, "one hour of rewards");
        assertEq(reward.balanceOf(address(this)), 3_600 ether, "staker received one hour");
        (,,, uint128 remaining) = gauge.incentive();
        assertEq(remaining, BUDGET - 3_600 ether, "remaining decremented once");
    }

    /// Topping up an active schedule still settles the time already streamed at the old rate
    /// and rolls the unstreamed leftover into the new week.
    function test_patched_topUpSettlesAccruedAndAddsLeftover() public {
        vm.warp(TS);
        Token reward = new Token();
        Gauge gauge = new Gauge(reward);
        gauge.seed(address(this), uint64(TS));
        reward.mint(address(gauge), 2 * BUDGET);
        gauge.upsertIncentive(BUDGET);

        vm.warp(TS + 1 days);
        gauge.claim();
        assertEq(gauge.paid(), 86_400 ether, "day 1 at 1 RWD/s");

        vm.warp(TS + 2 days);
        uint128 rate = gauge.upsertIncentive(BUDGET);
        // The top-up checkpoint pays day 2 at the old rate before the rate changes.
        assertEq(gauge.paid(), 86_400 ether, "day 2 settled by the top-up");
        assertEq(reward.balanceOf(address(this)), 172_800 ether, "two days received");
        // Leftover: 5 days at 1 RWD/s = 432,000 RWD, added to the new 604,800 RWD.
        (uint128 newRate, uint64 periodFinish, uint64 lastUpdate, uint128 remaining) = gauge.incentive();
        assertEq(remaining, BUDGET + 432_000 ether, "new budget plus leftover");
        assertEq(newRate, rate, "rate stored");
        assertEq(rate, uint128((BUDGET + 432_000 ether) / 7 days), "rate = total / WEEK");
        assertEq(periodFinish, TS + 2 days + 7 days, "new week");
        assertEq(lastUpdate, TS + 2 days, "lastUpdate now");
        assertEq(gauge.poolLast(), TS + 2 days, "checkpoint now");
    }
}
