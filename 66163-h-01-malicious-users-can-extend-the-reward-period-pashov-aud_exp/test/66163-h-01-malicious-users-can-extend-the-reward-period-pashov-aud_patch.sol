// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in the mid-cycle branch of
// GaugeRewardDistributor._handleRewardNotification the new rate is (amount + leftover)
// divided by the time still left in the cycle. That division is one assembly statement so
// the trace can stop on it, and periodFinish is no longer moved, as Pashov's recommendation
// for H-01 asks. The rest of the distributor, the Exploit, and the run it performs are unchanged.
import "../patch/src/test/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud.sol";

// Patch verification for finding 66163 (a tiny mid-cycle notify dilutes the rate and
// stretches the reward period). The control (the dilution happens on the original code)
// is the PoC's own test,
// test/66163-h-01-malicious-users-can-extend-the-reward-period-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66163PatchTest is Test {
    uint256 internal constant OLD_RATE = 1e18;
    uint256 internal constant LEFTOVER = 6 days * 1e18;

    /// Same run, patched distributor: the 1-token notify raises the rate instead of
    /// diluting it, so the exploit's own check `newRate < oldRate` fails and the run
    /// reverts. The same seed + notify done directly shows the harm is gone: the rate is
    /// above 1 token per second, periodFinish is unchanged and the stream is covered.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        GaugeRewardDistributor dist = e.dist();

        vm.expectRevert(bytes("rate not diluted"));
        e.run();

        // The run was rolled back: no cycle stored, no tokens moved.
        (uint256 r0,, uint256 f0) = dist.rd();
        assertEq(r0, 0, "no rate stored");
        assertEq(f0, 0, "no finish stored");
        assertEq(token.balanceOf(address(dist)), 0, "distributor holds nothing");
        assertEq(token.balanceOf(address(e)), LEFTOVER + 1e18, "exploit keeps its tokens");

        // The exact sequence of the exploit, done from this contract on a fresh patched
        // distributor: seed 6 days at 1 token/s, then notify 1 token.
        RewardToken t = new RewardToken();
        GaugeRewardDistributor d = new GaugeRewardDistributor(t);
        t.mint(address(this), LEFTOVER + 1e18);
        t.approve(address(d), type(uint256).max);
        uint256 oldFinish = block.timestamp + 6 days;
        d.seedActiveCycle(OLD_RATE, oldFinish);
        d.notifyRewardAmount(1e18);

        (uint256 rate,, uint256 finish) = d.rd();
        uint256 held = t.balanceOf(address(d));
        uint256 obligation = rate * (finish - block.timestamp);
        uint256 sum = LEFTOVER + 1e18;

        assertEq(rate, sum / 6 days, "rate = (leftover + amount) / remaining");
        assertGt(rate, OLD_RATE, "rate not diluted");
        assertEq(finish, oldFinish, "periodFinish not extended");
        assertGe(rate * 6 days, OLD_RATE * 6 days, "staker window not reduced");
        assertEq(held, sum, "held = leftover + 1 token");
        assertLe(obligation, held, "stream is covered by the balance");
        assertLt(held - obligation, 6 days, "short only by division dust");

        console2.log("patched rate (wei/s)", rate);
        console2.log("patched periodFinish", finish);
        console2.log("obligation", obligation);
        console2.log("held", held);
    }

    /// The patched distributor still works for honest notifiers: a notify after the
    /// cycle ended starts a new cycle exactly as before, a real mid-cycle top-up raises
    /// the rate over the time left, and repeated tiny notifies can never lower the rate
    /// or push periodFinish out.
    function test_patched_notifyStartsCyclesAndTopsUp() public {
        RewardToken t = new RewardToken();
        GaugeRewardDistributor d = new GaugeRewardDistributor(t);
        t.mint(address(this), 2_000_000e18);
        t.approve(address(d), type(uint256).max);

        // New cycle (unchanged branch): 7 days of rewards from the next cycle start.
        uint256 amount = 7 days * 1e18;
        d.notifyRewardAmount(amount);
        (uint256 rate, uint256 lastUpdate, uint256 finish) = d.rd();
        uint256 cycleStart = ((block.timestamp / 7 days) + 1) * 7 days;
        assertEq(rate, amount / 7 days, "new cycle rate");
        assertEq(lastUpdate, cycleStart, "starts at the next cycle");
        assertEq(finish, cycleStart + 7 days, "finish = start + DURATION");

        // Mid-cycle honest top-up of 2 days' worth with 4 days left.
        vm.warp(finish - 4 days);
        uint256 leftover = 4 days * rate;
        uint256 topUp = 2 days * 1e18;
        d.notifyRewardAmount(topUp);
        (uint256 rate2,, uint256 finish2) = d.rd();
        assertEq(finish2, finish, "finish unchanged by a top-up");
        assertEq(rate2, (topUp + leftover) / 4 days, "rate over the 4 days left");
        assertEq(rate2, 1.5e18, "1 token/s + 2 days spread over 4 days");
        assertEq(rate2 * (finish2 - block.timestamp), topUp + leftover, "stream = leftover + top-up");

        // Ten 1-wei notifies spread over the cycle: the rate never drops, finish stays.
        uint256 last = rate2;
        for (uint256 i = 0; i < 10; i++) {
            vm.warp(block.timestamp + 6 hours);
            d.notifyRewardAmount(1);
            (uint256 r,, uint256 f) = d.rd();
            assertGe(r, last, "tiny notify never dilutes");
            assertEq(f, finish, "tiny notify never extends");
            last = r;
        }

        // After the cycle ends the next notify opens a fresh cycle as before.
        vm.warp(finish);
        d.notifyRewardAmount(amount);
        (uint256 rate3, uint256 lastUpdate3, uint256 finish3) = d.rd();
        assertEq(rate3, 1e18, "fresh cycle rate");
        assertEq(lastUpdate3, ((finish / 7 days) + 1) * 7 days, "fresh cycle start");
        assertEq(finish3, lastUpdate3 + 7 days, "fresh cycle finish");
    }
}
