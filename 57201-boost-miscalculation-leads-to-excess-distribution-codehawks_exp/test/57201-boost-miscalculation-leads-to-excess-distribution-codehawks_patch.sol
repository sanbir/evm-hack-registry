// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge._getBaseWeight
// returns stakeOf[account] instead of the controller's gauge weight. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Token, GaugeController, BaseGauge} from
    "../patch/src/test/57201-boost-miscalculation-leads-to-excess-distribution-codehawks.sol";

// Patch verification for finding 57201 (gauge weight used as every staker's base weight).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57201-boost-miscalculation-leads-to-excess-distribution-codehawks_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57201PatchTest is Test {
    uint256 constant REWARD = 1000 ether;
    uint256 constant FAIR_SMALL = 117647058823529410000; // 2000 / 17000 of 1000, at the PoC's index
    uint256 constant FAIR_MID = 294117647058823525000; // 5000 / 17000
    uint256 constant FAIR_WHALE = 588235294117647050000; // 10000 / 17000

    /// Same attack, patched gauge: the 2000 stake no longer earns the whale's amount, so
    /// run() stops at its "equal weights" check and nothing leaves the gauge.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BaseGauge gauge = e.gauge();
        Token token = e.token();

        assertEq(gauge.earned(address(e)), FAIR_SMALL, "small stake earns its share");
        assertEq(gauge.earned(e.whale()), FAIR_WHALE, "whale earns 5x the small stake");
        assertEq(gauge.earned(e.whale()), 5 * gauge.earned(address(e)), "proportional to stake");

        vm.expectRevert(bytes("equal weights"));
        e.run();

        // Nothing was paid out: the gauge keeps the whole 1000 reward.
        assertEq(token.balanceOf(address(gauge)), REWARD, "gauge keeps 1000");
        assertEq(token.balanceOf(address(e)), 0, "small staker got no slice");
        assertEq(e.received(), 0, "no claim recorded");
    }

    /// Honest flow: all three stakers claim, each is paid in proportion to stake, and the
    /// payouts fit inside the notified 1000 (the vulnerable gauge would need ~1764.7).
    function test_patched_payoutsFollowStakeAndFitTheReward() public {
        Token token = new Token();
        GaugeController controller = new GaugeController(10000 ether);
        uint256 index = (REWARD * 1e18) / 17000 ether;
        BaseGauge gauge = new BaseGauge(token, address(controller), index);

        address small = address(0x51);
        address mid = address(0x52);
        address whale = address(0x53);
        gauge.setStake(small, 2000 ether);
        gauge.setStake(mid, 5000 ether);
        gauge.setStake(whale, 10000 ether);
        token.mint(address(gauge), REWARD);

        vm.prank(small);
        uint256 a = gauge.claim();
        vm.prank(mid);
        uint256 b = gauge.claim();
        vm.prank(whale);
        uint256 c = gauge.claim();

        assertEq(a, FAIR_SMALL, "small paid 117.647");
        assertEq(b, FAIR_MID, "mid paid 294.118");
        assertEq(c, FAIR_WHALE, "whale paid 588.235");
        assertEq(token.balanceOf(whale), FAIR_WHALE, "whale paid in full");
        assertLe(a + b + c, REWARD, "payouts fit the reward");
        assertEq(token.balanceOf(address(gauge)), REWARD - (a + b + c), "only rounding dust left");
        assertEq(gauge.earned(address(0x54)), 0, "no stake, no reward");
    }
}
