// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GaugeV1.notifyRewardAmount
// first transferFroms amount_ from the escrow vote manager, then reads the balance and
// campaigns it, as EYWA's fixed GaugeV1 does. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    EywaToken,
    DistributionCreator,
    GaugeV1
} from "../patch/src/test/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e.sol";

// Patch verification for finding 44335 (GaugeV1.notifyRewardAmount campaigns the gauge
// balance and never pulls amount_). The control (stakers get 200 instead of the notified
// 1,000 on the original code) is the PoC's own test,
// test/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44335PatchTest is Test {
    address internal constant STAKER = 0x000000000000000000000000000000000000bEEF;

    /// Same run, patched gauge: the notified 1,000 is pulled in, so the campaign is the
    /// full 1,200 balance, not the stale 200. The exploit's check that the campaign used
    /// 200 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EywaToken eywa = e.eywa();
        GaugeV1 gauge = e.gauge();
        DistributionCreator creator = e.creator();

        vm.expectRevert(bytes("campaign used 200"));
        e.run();

        // Rolled back: no 200-only campaign was paid out.
        assertEq(eywa.balanceOf(STAKER), 0, "no short campaign paid");
        assertEq(creator.lastAmount(), 0, "no campaign recorded");
        assertEq(eywa.balanceOf(address(gauge)), 200e18, "gauge still holds its 200");
        assertEq(eywa.balanceOf(address(e)), 1000e18, "manager still holds its 1000");

        // The same notification, sent by the manager (the Exploit contract) on the
        // patched gauge: the notified 1,000 leaves the manager and reaches the stakers.
        vm.startPrank(address(e));
        eywa.approve(address(gauge), 1000e18);
        gauge.notifyRewardAmount(1000e18);
        vm.stopPrank();

        assertEq(creator.lastAmount(), 1200e18, "campaign = 200 leftover + 1000 notified");
        assertEq(eywa.balanceOf(STAKER), 1200e18, "stakers receive the notified 1000 (+ the 200 leftover)");
        assertEq(eywa.balanceOf(address(e)), 0, "manager paid the 1000");
        assertEq(eywa.balanceOf(address(gauge)), 0, "gauge distributed everything");
        console2.log("patched campaign amount (wei)");
        console2.log(creator.lastAmount());
    }

    /// Honest flow on a fresh gauge: a notification of 1,000 pulls exactly 1,000 from the
    /// manager and campaigns exactly 1,000.
    function test_patched_notifyPullsAndCampaignsAmount() public {
        EywaToken eywa = new EywaToken();
        DistributionCreator creator = new DistributionCreator(eywa, STAKER);
        GaugeV1 gauge = new GaugeV1(address(eywa), creator, address(this));
        eywa.mint(address(this), 1000e18);
        eywa.approve(address(gauge), 1000e18);

        gauge.notifyRewardAmount(1000e18);

        assertEq(creator.lastAmount(), 1000e18, "campaign amount is amount_");
        assertEq(eywa.balanceOf(STAKER), 1000e18, "stakers received 1000");
        assertEq(eywa.balanceOf(address(this)), 0, "manager paid the 1000");
        assertEq(eywa.balanceOf(address(gauge)), 0, "nothing left in the gauge");
        assertEq(eywa.allowance(address(this), address(gauge)), 0, "allowance used up");
    }

    /// A notification below the creator's minimum is still pulled in and kept; the next
    /// notification campaigns both. Only the escrow vote manager can notify.
    function test_patched_belowMinimumCarriesOver() public {
        EywaToken eywa = new EywaToken();
        DistributionCreator creator = new DistributionCreator(eywa, STAKER);
        GaugeV1 gauge = new GaugeV1(address(eywa), creator, address(this));
        eywa.mint(address(this), 200e18);
        eywa.approve(address(gauge), 200e18);

        // 100e18 * 1 hours / 1 weeks = 0.595e18 < 1e18 minimum: no campaign yet.
        gauge.notifyRewardAmount(100e18);
        assertEq(creator.lastAmount(), 0, "no campaign below the minimum");
        assertEq(eywa.balanceOf(address(gauge)), 100e18, "the 100 is held by the gauge");
        assertEq(eywa.balanceOf(STAKER), 0, "nothing paid yet");

        // 200e18 * 1 hours / 1 weeks = 1.19e18 >= 1e18: campaign the accumulated 200.
        gauge.notifyRewardAmount(100e18);
        assertEq(creator.lastAmount(), 200e18, "campaign = both notifications");
        assertEq(eywa.balanceOf(STAKER), 200e18, "stakers received both");
        assertEq(eywa.balanceOf(address(this)), 0, "manager paid both");

        vm.prank(address(0xBAD));
        vm.expectRevert(GaugeV1.UnauthorizedCaller.selector);
        gauge.notifyRewardAmount(1);
    }
}
