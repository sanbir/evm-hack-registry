// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge._calculatePendingRewards
// no longer copies the distributor's getRewardRate into currentRate; it pays the rate this
// gauge was notified, as the Pashov recommendation asks. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66355-h-14-incorrect-reward-calculation-in-calculatependingreward.sol";

// Patch verification for finding 66355 (BaseGauge pays the distributor-wide reward rate).
// The control (the overpayment happens on the original code) is the PoC's own test,
// test/66355-h-14-incorrect-reward-calculation-in-calculatependingreward_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66355PatchTest is Test {
    /// Same run, patched gauge: claim pays the notified 100 ether, not the distributor's
    /// 200 ether, so the exploit's check that it was paid 200 ether fails and the run is
    /// rolled back. The other gauge's 100 ether stays in the pot.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        BaseGauge gauge = e.gauge();
        assertEq(e.distributor().getRewardRate(address(token)), 200 ether, "setup: distributor-wide rate");
        assertEq(gauge.notifiedRate(), 100 ether, "setup: this gauge's notified rate");
        assertEq(token.balanceOf(address(gauge)), 200 ether, "setup: pot");

        vm.expectRevert(bytes("claimed"));
        e.run();

        // Nothing was paid: the pot is intact and the rate was not overwritten.
        assertEq(token.balanceOf(address(this)), 0, "attacker paid nothing");
        assertEq(token.balanceOf(address(gauge)), 200 ether, "pot intact");
        assertEq(gauge.currentRate(), 100 ether, "rate is the notified rate");

        // The same steps outside the exploit's require: one share, one second, the
        // distributor still answering 200 ether. The patched claim pays 100 ether.
        gauge.stake(address(this), 1 ether);
        uint256 paid = gauge.claim(address(this), address(token));
        assertEq(paid, 100 ether, "paid the notified rate");
        assertEq(token.balanceOf(address(this)), 100 ether, "staker balance");
        assertEq(token.balanceOf(address(gauge)), 100 ether, "other gauge's 100 ether remains");
        assertEq(gauge.currentRate(), 100 ether, "distributor rate not copied");
        console2.log("patched claim pays");
        console2.log(paid);
    }

    /// The patched gauge still pays stakers: rewards accrue at the notified rate, pro rata
    /// to stake and to elapsed time, and match claimFixed (the PoC's reference path).
    function test_patched_claimPaysNotifiedRateProRata() public {
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        RewardToken token = new RewardToken();
        Distributor shared = new Distributor(200 ether);
        BaseGauge gauge = new BaseGauge(token, address(shared), 100 ether, 1000 ether);

        gauge.stake(alice, 3 ether);
        gauge.stake(bob, 1 ether);

        // t = 1, lastUpdate = 0: one second, alice holds 3/4 of the supply.
        assertEq(gauge.fairPayout(alice), 75 ether, "fair alice");
        assertEq(gauge.claim(alice, address(token)), 75 ether, "alice claim");
        assertEq(token.balanceOf(alice), 75 ether, "alice paid");

        // Two more seconds, bob holds 1/4 of the supply.
        vm.warp(3);
        assertEq(gauge.fairPayout(bob), 50 ether, "fair bob");
        assertEq(gauge.claim(bob, address(token)), 50 ether, "bob claim");
        assertEq(token.balanceOf(bob), 50 ether, "bob paid");
        assertEq(token.balanceOf(address(gauge)), 875 ether, "pot pays only what accrued");
        assertEq(gauge.currentRate(), 100 ether, "notified rate kept");

        // Same accrual through claim and through claimFixed on twin gauges.
        BaseGauge viaClaim = new BaseGauge(token, address(shared), 100 ether, 1000 ether);
        BaseGauge viaFixed = new BaseGauge(token, address(shared), 100 ether, 1000 ether);
        viaClaim.stake(alice, 1 ether);
        viaFixed.stake(alice, 1 ether);
        vm.warp(5);
        assertEq(viaClaim.claim(alice, address(token)), viaFixed.claimFixed(alice), "claim == claimFixed");
        assertEq(token.balanceOf(address(viaClaim)), token.balanceOf(address(viaFixed)), "same pot left");

        // No distributor configured: the notified rate is paid as well.
        BaseGauge standalone = new BaseGauge(token, address(0), 100 ether, 1000 ether);
        standalone.stake(bob, 1 ether);
        vm.warp(6);
        assertEq(standalone.claim(bob, address(token)), 600 ether, "6 seconds at 100 ether");
    }
}
