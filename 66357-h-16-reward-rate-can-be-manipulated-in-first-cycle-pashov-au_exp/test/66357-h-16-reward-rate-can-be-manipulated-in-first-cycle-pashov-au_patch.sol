// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in the first-cycle branch of
// GaugeRewardsDistributor._handleRewardNotification the new rate is added to the stored
// rate (rd.rate += ...) instead of replacing it, as Pashov's H-16 recommendation asks
// ("accrue the rewards in the first cycle"). Everything else is the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au.sol";

// Patch verification for finding 66357 (Regnum Aurum H-16, first-cycle reward rate replaced).
// The control (the dust notify wipes the rate on the original code) is the PoC's own test,
// test/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66357PatchTest is Test {
    /// Same run, patched distributor: the 1000-wei notify adds 1 to the rate instead of
    /// replacing 1e18 with 1, so the cycle pays both notifies and the exploit's check that
    /// the cycle pays only the dust reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        GaugeRewardsDistributor dist = e.dist();

        vm.expectRevert(bytes("cycle pays more than the dust notify"));
        e.run();

        // The run was rolled back: nothing is stuck, the exploit still holds its tokens.
        assertEq(e.stuck(), 0, "nothing stuck");
        assertEq(e.payout(), 0, "no payout recorded");
        assertEq(token.balanceOf(address(dist)), 0, "distributor untouched");
        assertEq(token.balanceOf(address(e)), 1000e18 + 1000, "exploit keeps its tokens");

        // Replay the same two notifies outside the exploit's assertions: the rate covers both.
        token.mint(address(this), 1000e18 + 1000);
        token.approve(address(dist), type(uint256).max);
        dist.notifyRewardAmount(1000e18);
        dist.notifyRewardAmount(1000);
        (uint256 rate,,) = dist.rewardData(address(token));
        assertEq(rate, 1e18 + 1, "rate = 1000e18/1000 + 1000/1000");
        assertEq(dist.cyclePayout(), 1000e18 + 1000, "the cycle pays both notifies");
        assertEq(token.balanceOf(address(dist)) - dist.cyclePayout(), 0, "nothing left undistributed");
        console2.log("patched rate", rate);
        console2.log("patched cyclePayout", dist.cyclePayout());
    }

    /// Honest use still works: a single notify sets rate = amount / duration, and several
    /// honest notifies in the first cycle add up; the period still ends at firstCycleStart.
    function test_patched_firstCycleNotifiesAccrue() public {
        MockToken t = new MockToken("REG");
        GaugeRewardsDistributor d = new GaugeRewardsDistributor(t);
        t.mint(address(this), 600e18);
        t.approve(address(d), type(uint256).max);

        d.notifyRewardAmount(100e18);
        (uint256 rate, uint256 last, uint256 finish) = d.rewardData(address(t));
        assertEq(rate, 1e17, "single notify: 100e18 / 1000");
        assertEq(last, block.timestamp, "lastUpdateTime");
        assertEq(finish, d.firstCycleStart(), "period ends at firstCycleStart");
        assertEq(d.cyclePayout(), 100e18, "single notify pays its amount");

        vm.warp(block.timestamp + 10);
        d.notifyRewardAmount(200e18);
        d.notifyRewardAmount(300e18);
        (rate,,) = d.rewardData(address(t));
        assertEq(rate, 6e17, "three notifies: 0.1 + 0.2 + 0.3 per second");
        assertEq(d.cyclePayout(), 600e18, "cycle pays all three notifies");
        assertEq(t.balanceOf(address(d)), 600e18, "all tokens in the distributor");
    }
}
