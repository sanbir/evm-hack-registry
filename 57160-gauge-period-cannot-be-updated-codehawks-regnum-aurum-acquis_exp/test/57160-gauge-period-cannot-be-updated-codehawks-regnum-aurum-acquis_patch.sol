// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GaugeController.distribute
// calls gauge.updatePeriod() before gauge.notifyRewardAmount(), as the Codehawks
// recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import {
    Exploit,
    RewardToken,
    BaseGauge,
    GaugeController,
    RewardCapExceeded
} from "../patch/src/test/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis.sol";

// Patch verification for finding 57160 (GaugeController never calls updatePeriod).
// The control (the 1000 RAAC gets stuck on the original code) is the PoC's own test,
// test/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57160PatchTest is Test {
    address internal constant STAKER = address(0xB0B);

    /// Same run, patched controller: distribute rolls the ended period, the notify is
    /// accepted and the staker's claim pays 1000, so the run's check that the notify
    /// reverted fails. Replaying the same steps on the same contracts shows the 1000 RAAC
    /// reaches the staker instead of staying in the gauge.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        BaseGauge gauge = e.gauge();
        GaugeController controller = e.controller();
        assertEq(gauge.distributed(), 1000 ether, "setup: expired period filled the cap");
        assertEq(gauge.periodFinish(), 1, "setup: period ended");

        vm.expectRevert(bytes("notify"));
        e.run();

        // The run was rolled back as a whole: nothing minted, nothing stuck.
        assertEq(token.balanceOf(address(gauge)), 0, "nothing stuck");
        assertEq(gauge.accounted(), 0, "rolled back");

        // The same steps outside the run's assertions: fund the gauge, distribute, claim.
        token.mint(address(this), 1000 ether);
        token.transfer(address(gauge), 1000 ether);
        controller.distribute(1000 ether);
        assertEq(gauge.periodFinish(), block.timestamp + 7 days, "new period started");
        assertEq(gauge.distributed(), 1000 ether, "new period's cap used");
        assertEq(gauge.accounted(), 1000 ether, "1000 accounted");

        uint256 got = gauge.claim(STAKER);
        assertEq(got, 1000 ether, "staker paid");
        assertEq(token.balanceOf(STAKER), 1000 ether, "staker holds 1000");
        assertEq(token.balanceOf(address(gauge)), 0, "gauge emptied");
        console2.log("patched claim (wei)", got);
    }

    /// The emission cap still holds inside a running period: a second full emission in the
    /// same period reverts, and the next period accepts it again once it has ended.
    function test_patched_capStillEnforcedWithinPeriod() public {
        vm.warp(1_740_000_000);
        RewardToken token = new RewardToken();
        BaseGauge gauge = new BaseGauge(token, 1000 ether);
        GaugeController controller = new GaugeController(gauge);
        gauge.setController(address(controller));
        gauge.stake(STAKER, 1 ether);

        token.mint(address(gauge), 3000 ether);

        controller.distribute(1000 ether);
        uint256 finish = gauge.periodFinish();
        assertEq(finish, block.timestamp + 7 days, "period rolled");
        assertEq(gauge.accounted(), 1000 ether, "first emission");

        // Same period: updatePeriod is a no-op, the cap is full, the notify reverts.
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(RewardCapExceeded.selector);
        controller.distribute(1);
        assertEq(gauge.periodFinish(), finish, "period not reset early");

        // Next period: the cap is cleared and a full emission is accepted.
        vm.warp(finish);
        controller.distribute(1000 ether);
        assertEq(gauge.accounted(), 2000 ether, "second emission");
        assertEq(gauge.distributed(), 1000 ether, "cap counts this period only");

        assertEq(gauge.claim(STAKER), 2000 ether, "staker paid both periods");
        assertEq(token.balanceOf(address(gauge)), 1000 ether, "unnotified 1000 left");
    }
}
