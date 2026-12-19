// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): vote_for_gauge_weights
// accepts a zero weight on a gauge that is no longer valid, the one-line change
// shipped in canto-verwa-protocol PR 3. Everything else is the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/26976-h-08-if-governance-removes-a-gauge-users-voting-power-for-th.sol";

// Patch verification for finding 26976 (H-08): remove_gauge strands vote_user_power.
// The control (the power stays stranded on the original code) is the PoC's own test,
// test/26976-h-08-if-governance-removes-a-gauge-users-voting-power-for-th_exp.sol.
//
// Run offline: forge test --offline -vv
contract GaugeRemovalPatchTest is Test {
    address internal constant GAUGE1 = address(0xBEEF1);
    address internal constant GAUGE2 = address(0xBEEF2);

    /// Same run, patched controller: voting 0 on the removed gauge now succeeds, so
    /// the run's check that the call must revert fails and the removal is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GaugeController gc = e.gc();
        assertEq(gc.vote_user_power(address(e)), 10_000, "baseline booked");
        assertTrue(gc.isValidGauge(e.GAUGE1()), "gauge1 live before run");

        vm.expectRevert(
            bytes("expected vote_for_gauge_weights(gauge1, 0) to revert (Invalid gauge address)")
        );
        e.run();

        // The run reverted, so remove_gauge did not commit. The 10,000 bps stay
        // on a gauge that is still valid — they are not stranded on a removed one.
        assertTrue(gc.isValidGauge(e.GAUGE1()), "removal rolled back");
        assertEq(gc.vote_user_power(address(e)), 10_000, "power still on the live gauge");
        (, uint256 power, uint256 end) = gc.vote_user_slopes(address(e), e.GAUGE1());
        assertEq(power, 10_000, "slope power unchanged");
        assertGt(end, block.timestamp, "slope end still in the future");
        console2.log("patched run reverted; power still booked on live gauge1");
        console2.log(gc.vote_user_power(address(e)));
    }

    /// After governance removes a gauge the voter voted on, weight 0 releases that
    /// allocation and the same 10,000 bps can be placed on another live gauge.
    /// A nonzero weight on the removed gauge is still rejected.
    function test_patched_zeroVoteReleasesRemovedGaugePower() public {
        (MockVotingEscrow ve, GaugeController gc) = _setup();

        gc.vote_for_gauge_weights(GAUGE1, 10_000);
        assertEq(gc.vote_user_power(address(this)), 10_000, "all-in");

        gc.remove_gauge(GAUGE1);
        assertFalse(gc.isValidGauge(GAUGE1), "gauge1 removed");
        assertEq(gc.vote_user_power(address(this)), 10_000, "removal does not itself clear power");

        // Moving the full budget onto gauge2 before withdrawing still hits the cap.
        vm.expectRevert(bytes("Used too much power"));
        gc.vote_for_gauge_weights(GAUGE2, 10_000);

        // A fresh nonzero vote on the removed gauge is still forbidden.
        vm.expectRevert(bytes("Can only vote 0 on non-gauges"));
        gc.vote_for_gauge_weights(GAUGE1, 1);

        uint256 sumBefore = gc.get_total_weight();
        gc.vote_for_gauge_weights(GAUGE1, 0);
        assertEq(gc.vote_user_power(address(this)), 0, "power released");
        (, uint256 released,) = gc.vote_user_slopes(address(this), GAUGE1);
        assertEq(released, 0, "gauge1 slope power cleared");

        gc.vote_for_gauge_weights(GAUGE2, 10_000);
        assertEq(gc.vote_user_power(address(this)), 10_000, "power reused on gauge2");
        (, uint256 on2,) = gc.vote_user_slopes(address(this), GAUGE2);
        assertEq(on2, 10_000, "gauge2 slope power");
        assertTrue(gc.isValidGauge(GAUGE2), "gauge2 still valid");
        assertFalse(gc.isValidGauge(GAUGE1), "gauge1 stays removed");

        console2.log("sum bias before zero-vote");
        console2.log(sumBefore);
        console2.log("power after release and revote");
        console2.log(gc.vote_user_power(address(this)));
        console2.log("total weight after revote");
        console2.log(gc.get_total_weight());
    }

    /// Honest votes on gauges that stay listed still add, replace, and clear power.
    function test_patched_liveGaugeVotesStillAccount() public {
        (, GaugeController gc) = _setup();

        gc.vote_for_gauge_weights(GAUGE1, 6_000);
        gc.vote_for_gauge_weights(GAUGE2, 4_000);
        assertEq(gc.vote_user_power(address(this)), 10_000, "split uses the full budget");
        (, uint256 p1,) = gc.vote_user_slopes(address(this), GAUGE1);
        (, uint256 p2,) = gc.vote_user_slopes(address(this), GAUGE2);
        assertEq(p1, 6_000, "gauge1 power");
        assertEq(p2, 4_000, "gauge2 power");

        // Replacing the gauge1 vote frees the difference.
        gc.vote_for_gauge_weights(GAUGE1, 2_500);
        assertEq(gc.vote_user_power(address(this)), 6_500, "6000 replaced by 2500");
        (, p1,) = gc.vote_user_slopes(address(this), GAUGE1);
        assertEq(p1, 2_500, "gauge1 slope updated");

        // Weight 0 on a live gauge clears that leg only.
        gc.vote_for_gauge_weights(GAUGE1, 0);
        assertEq(gc.vote_user_power(address(this)), 4_000, "only gauge2 remains");
        (, p1,) = gc.vote_user_slopes(address(this), GAUGE1);
        (, p2,) = gc.vote_user_slopes(address(this), GAUGE2);
        assertEq(p1, 0, "gauge1 cleared");
        assertEq(p2, 4_000, "gauge2 untouched");

        vm.expectRevert(bytes("Used too much power"));
        gc.vote_for_gauge_weights(GAUGE1, 7_000);

        vm.expectRevert(bytes("Invalid user weight"));
        gc.vote_for_gauge_weights(GAUGE2, 10_001);

        // Removing a gauge nobody voted on does not touch the remaining allocation.
        address unused = address(0xBEEF3);
        gc.add_gauge(unused);
        gc.remove_gauge(unused);
        assertEq(gc.vote_user_power(address(this)), 4_000, "unused removal is a no-op for power");
        assertTrue(gc.isValidGauge(GAUGE2), "gauge2 still listed");

        console2.log("live votes: power left on gauge2");
        console2.log(gc.vote_user_power(address(this)));
    }

    function _setup() internal returns (MockVotingEscrow ve, GaugeController gc) {
        ve = new MockVotingEscrow();
        gc = new GaugeController(address(ve), address(this));
        ve.setUser(address(this), 1e15, block.timestamp + 1825 days);
        gc.add_gauge(GAUGE1);
        gc.change_gauge_weight(GAUGE1, 100);
        gc.add_gauge(GAUGE2);
        gc.change_gauge_weight(GAUGE2, 100);
    }
}
