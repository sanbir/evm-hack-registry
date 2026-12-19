// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: GaugeController._get_weight floors pt.slope when a scheduled
// changes_weight decrease is larger than the stored slope. Layout and the
// external interface match the vulnerable file, including Exploit.run().
import "../patch/src/test/26973-h-05-it-is-possible-to-dos-all-the-functions-related-to-some.sol";

// The control (the underflow on the original code) is the PoC's own test,
// test/26973-h-05-it-is-possible-to-dos-all-the-functions-related-to-some_exp.sol.
//
// Run offline: forge test --offline -vv
contract GaugeControllerUnderflowDosPatchTest is Test {
    uint256 internal constant WEEK = 7 days;

    function _pointsWeightBiasSlot(address gauge, uint256 t) internal pure returns (bytes32) {
        bytes32 inner = keccak256(abi.encode(gauge, uint256(6)));
        return keccak256(abi.encode(t, inner));
    }

    function _changesWeightSlot(address gauge, uint256 t) internal pure returns (bytes32) {
        bytes32 inner = keccak256(abi.encode(gauge, uint256(7)));
        return keccak256(abi.encode(t, inner));
    }

    function _timeWeightSlot(address gauge) internal pure returns (bytes32) {
        return keccak256(abi.encode(gauge, uint256(8)));
    }

    function _plantUnderflowPrecondition(GaugeController gc, address gauge, uint256 bias, uint256 slopeDecrease)
        internal
    {
        uint256 t0 = (block.timestamp / WEEK) * WEEK;
        uint256 t1 = t0 + WEEK;
        vm.store(address(gc), _pointsWeightBiasSlot(gauge, t0), bytes32(bias));
        vm.store(address(gc), _timeWeightSlot(gauge), bytes32(t0));
        vm.store(address(gc), _changesWeightSlot(gauge, t1), bytes32(slopeDecrease));
    }

    /// Same planted checkpoint and the same Exploit.run(). checkpoint_gauge no
    /// longer underflows, so run()'s require that it revert fails and the gauge
    /// weight is unchanged. A later checkpoint on that same state succeeds.
    function test_patched_exploitBlocked() public {
        vm.warp(1706075008);

        Exploit e = new Exploit();
        GaugeController gc = e.gc();
        address gauge1 = e.GAUGE1();

        _plantUnderflowPrecondition(gc, gauge1, 5 ether, 1e15);

        vm.expectRevert(bytes("expected checkpoint_gauge to revert (underflow not present)"));
        e.run();

        assertTrue(gc.isValidGauge(gauge1), "gauge still listed");
        uint256 t0 = (block.timestamp / WEEK) * WEEK;
        uint256 t1 = t0 + WEEK;
        assertEq(gc.changes_weight(gauge1, t1), 1e15, "pending exit still stored");

        gc.checkpoint_gauge(gauge1);
        assertEq(gc.get_gauge_weight(gauge1), 5 ether, "weight kept");
        (uint256 bias, uint256 slope) = gc.points_weight(gauge1, t1);
        assertEq(bias, 5 ether, "checkpoint bias");
        assertEq(slope, 0, "slope floored");
        assertTrue(gc.isValidGauge(gauge1), "not removed");

        gc.checkpoint_gauge(gauge1);
        assertEq(gc.get_gauge_weight(gauge1), 5 ether, "second checkpoint");

        console2.log("patched checkpoint weight");
        console2.log(gc.get_gauge_weight(gauge1));
        console2.log("patched checkpoint slope");
        console2.log(slope);
    }

    /// Honest vote: governance sets a weight, a user votes, and two weeks of
    /// catch-up subtract a zero scheduled change (slope stays the user's slope,
    /// bias decays). Governance can then overwrite the weight and remove the gauge.
    function test_patched_voteDecayThenRemove() public {
        uint256 t0 = 604_800 * 1000;
        vm.warp(t0);

        MockVotingEscrow ve = new MockVotingEscrow();
        GaugeController gc = new GaugeController(address(ve), address(this));
        address gauge1 = address(0xCAFE2);
        address user1 = makeAddr("user1");
        uint256 slopeIn = 1e15;

        ve.setUser(user1, int128(int256(slopeIn)), t0 + 10 weeks);
        gc.add_gauge(gauge1);
        gc.change_gauge_weight(gauge1, 1 ether);
        vm.prank(user1);
        gc.vote_for_gauge_weights(gauge1, 10_000);

        vm.warp(t0 + 3 weeks);
        gc.checkpoint_gauge(gauge1);

        uint256 storedWeek = t0 + 4 weeks;
        (uint256 bias, uint256 slope) = gc.points_weight(gauge1, storedWeek);
        assertEq(slope, slopeIn, "exit not due: slope kept");
        assertEq(bias, 1 ether + slopeIn * 6 weeks, "bias decayed three steps");
        assertEq(gc.get_gauge_weight(gauge1), bias, "weight");

        gc.change_gauge_weight(gauge1, 2 ether);
        assertEq(gc.get_gauge_weight(gauge1), 2 ether, "override");
        gc.remove_gauge(gauge1);
        assertFalse(gc.isValidGauge(gauge1), "removed");
        assertEq(gc.get_gauge_weight(gauge1), 0, "weight cleared");

        console2.log("honest decayed bias");
        console2.log(bias);
        console2.log("honest slope");
        console2.log(slope);
    }

    /// The zero-then-raise sequence from the original reproduction. After the
    /// floor, checkpoint, a further weight change, and remove_gauge all succeed.
    function test_patched_zeroThenRaiseStaysOperable() public {
        MockVotingEscrow ve = new MockVotingEscrow();
        GaugeController gc = new GaugeController(address(ve), address(this));

        address gauge1 = address(0xCAFE1);
        address user1 = makeAddr("user1");

        uint256 tStart = 604_800 * 1000;
        vm.warp(tStart);
        gc.add_gauge(gauge1);

        ve.setUser(user1, 1e15, tStart + 5 weeks);
        vm.prank(user1);
        gc.vote_for_gauge_weights(gauge1, 10_000);

        vm.warp(tStart + 2 weeks);
        gc.change_gauge_weight(gauge1, 0);

        vm.warp(tStart + 3 weeks);
        gc.change_gauge_weight(gauge1, 1 ether);

        vm.warp(tStart + 5 weeks);
        gc.checkpoint_gauge(gauge1);
        uint256 kept = gc.get_gauge_weight(gauge1);
        assertEq(kept, 1 ether, "raised weight kept");
        assertTrue(gc.isValidGauge(gauge1), "still listed");

        gc.change_gauge_weight(gauge1, 2 ether);
        assertEq(gc.get_gauge_weight(gauge1), 2 ether, "weight can change");

        gc.remove_gauge(gauge1);
        assertFalse(gc.isValidGauge(gauge1), "removed");
        assertEq(gc.get_gauge_weight(gauge1), 0, "removed weight");

        console2.log("after zero-then-raise checkpoint");
        console2.log(kept);
    }
}
