// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ProposalManager.CLOCK()
// returns block.timestamp, as EYWA's deployed ProposalManager.clock() does. There is no
// try/catch on the escrow token any more. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa.sol";

// Patch verification for finding 44336 (ProposalManager.CLOCK falls back to block.number).
// The control (the bug reproduces on the original code) is the PoC's own test,
// test/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44336PatchTest is Test {
    uint256 constant BLOCK = 100;
    uint256 constant TS = 1_700_000_000;

    /// Same run, patched clock: the snapshot is no longer block.number + 2 days, so the
    /// run's check for the buggy 172900 reverts. The proposal created by the same propose()
    /// call is Pending with a timestamp snapshot, exactly the fair schedule.
    function test_patched_exploitBlocked() public {
        vm.roll(BLOCK);
        vm.warp(TS);
        Exploit e = new Exploit();
        ProposalManager mgr = e.mgr();

        vm.expectRevert(bytes("snapshot is block.number + 2 days"));
        e.run();

        // The same propose() call on the patched manager.
        mgr.propose();
        assertEq(mgr.CLOCK(), TS, "clock is the timestamp");
        assertEq(mgr.proposalSnapshot(), TS + 2 days, "snapshot 1700172800");
        assertEq(mgr.proposalSnapshot(), mgr.fairSnapshot(), "snapshot equals the fair snapshot");
        assertEq(mgr.proposalDeadline(), TS + 2 days + 1 weeks, "deadline 1700777600");
        assertTrue(mgr.proposalSnapshot() != 172900, "no block-number snapshot");
        assertEq(mgr.state(), 0, "Pending, not Defeated");
        assertEq(mgr.state(), mgr.fairState(), "state equals the fair state");

        console2.log("snapshot", mgr.proposalSnapshot());
        console2.log("deadline", mgr.proposalDeadline());
        console2.log("state", mgr.state());
    }

    /// A proposal goes through the whole timestamp schedule: Pending for the 2-day voting
    /// delay, Active for the 1-week voting period, then closed. The block number has no
    /// influence on the clock.
    function test_patched_proposalLifecycleFollowsTimestamps() public {
        vm.roll(BLOCK);
        vm.warp(TS);
        ProposalManager mgr = new ProposalManager(new EscrowManager());
        mgr.propose();
        uint256 snap = mgr.proposalSnapshot();
        uint256 deadline = mgr.proposalDeadline();
        assertEq(snap, TS + 2 days, "snapshot");
        assertEq(deadline, snap + 1 weeks, "deadline");

        assertEq(mgr.state(), 0, "Pending at creation");
        vm.warp(snap - 1);
        assertEq(mgr.state(), 0, "Pending until the snapshot");
        vm.warp(snap);
        assertEq(mgr.state(), 1, "Active at the snapshot");
        vm.warp(deadline);
        assertEq(mgr.state(), 1, "Active through the deadline");
        vm.warp(deadline + 1);
        assertEq(mgr.state(), 2, "closed after the deadline");

        // The clock ignores the block number.
        vm.roll(50_000_000);
        vm.warp(TS + 123);
        assertEq(mgr.CLOCK(), TS + 123, "clock tracks block.timestamp");
    }
}
