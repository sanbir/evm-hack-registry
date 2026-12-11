// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge._calculatePendingRewards
// no longer copies the distributor's getRewardRate into currentRate; it pays the rate notified
// to this gauge, as the Pashov recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66176-h-14-incorrect-reward-calculation-in-calculatependingreward.sol";

// Patch verification for finding 66176 (BaseGauge pays the distributor-wide reward rate).
// The control (the gauge pays 200 ether and empties the pot on the original code) is the
// PoC's own test, test/66176-h-14-incorrect-reward-calculation-in-calculatependingreward_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66176PatchTest is Test {
    /// Same run, patched gauge: claim pays the notified 100 ether, so the exploit's check that
    /// it was paid the distributor-wide 200 ether fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        BaseGauge gauge = e.gauge();

        vm.expectRevert(bytes("claimed"));
        e.run();

        // Rolled back: the staker got nothing extra, the gauge keeps its 200 ether pot.
        assertEq(token.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(gauge)), 200 ether, "pot intact");

        // The same claim the exploit makes, outside the reverting wrapper: 100 ether, not 200.
        gauge.stake(address(this), 1 ether);
        uint256 got = gauge.claim(address(this), address(token));
        assertEq(got, 100 ether, "paid at the notified rate");
        assertEq(token.balanceOf(address(this)), 100 ether, "staker balance");
        assertEq(token.balanceOf(address(gauge)), 100 ether, "other gauge's 100 ether stays");
        assertEq(gauge.currentRate(), 100 ether, "rate not overwritten by the distributor");
        assertEq(e.distributor().getRewardRate(address(token)), 200 ether, "distributor still reports 200");
        console2.log("patched claim");
        console2.log(got);
    }

    /// The patched claim still accrues per second and splits pro rata between stakers,
    /// always at the notified rate, and matches fairPayout / claimFixed.
    function test_patched_claimPaysNotifiedRateProRata() public {
        RewardToken token = new RewardToken();
        Distributor distributor = new Distributor(200 ether);
        BaseGauge gauge = new BaseGauge(token, address(distributor), 100 ether, 1000 ether);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        gauge.stake(alice, 3 ether);
        gauge.stake(bob, 1 ether);

        vm.warp(block.timestamp + 4); // lastUpdate is 0, so 4 + 1 seconds are due
        uint256 elapsed = block.timestamp;
        assertEq(gauge.fairPayout(alice), 100 ether * elapsed * 3 / 4, "fair alice");
        uint256 paidAlice = gauge.claim(alice, address(token));
        assertEq(paidAlice, 100 ether * elapsed * 3 / 4, "alice paid at notified rate");
        assertEq(token.balanceOf(alice), paidAlice, "alice balance");

        // Two more seconds: bob's claim covers only the time since the last update.
        vm.warp(block.timestamp + 2);
        assertEq(gauge.fairPayout(bob), 100 ether * 2 / 4, "fair bob");
        uint256 paidBob = gauge.claim(bob, address(token));
        assertEq(paidBob, 50 ether, "bob paid 2s * 100 * 1/4");
        assertEq(token.balanceOf(address(gauge)), 1000 ether - paidAlice - paidBob, "pot debited exactly");
        assertEq(gauge.currentRate(), 100 ether, "rate stays notified");

        // Same result as the reference claimFixed path on a fresh gauge.
        BaseGauge g2 = new BaseGauge(token, address(distributor), 100 ether, 1000 ether);
        g2.stake(alice, 1 ether);
        vm.warp(block.timestamp + 3);
        uint256 viaClaim = g2.claim(alice, address(token));
        BaseGauge g3 = new BaseGauge(token, address(distributor), 100 ether, 1000 ether);
        g3.stake(alice, 1 ether);
        assertEq(viaClaim, g3.claimFixed(alice), "claim == claimFixed");
    }
}
