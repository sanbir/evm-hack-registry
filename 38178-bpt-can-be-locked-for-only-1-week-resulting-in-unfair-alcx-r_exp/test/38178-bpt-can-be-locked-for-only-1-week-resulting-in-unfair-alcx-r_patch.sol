// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.createLock
// requires the rounded-down unlock time to be at least nowTs + EPOCH, instead of the
// rounded-down ((nowTs + EPOCH) / WEEK) * WEEK. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/38178-bpt-can-be-locked-for-only-1-week-resulting-in-unfair-alcx-r.sol";

// Patch verification for finding 38178 (Alchemix VotingEscrow minimum-lock bypass).
// The control (Bob's ~7-day lock passes and earns Alice's reward on the original code)
// is the PoC's own test,
// test/38178-bpt-can-be-locked-for-only-1-week-resulting-in-unfair-alcx-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract MinLockCheckPatchTest is Test {
    uint256 constant NEXT_EPOCH_START = 1717632000; // a WEEK boundary (2840 * 1 weeks)
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);

    /// Same run, patched VotingEscrow: Alice's honest 2-week lock still passes, Bob's
    /// 7 days + 1 second lock now reverts, so the whole run is rolled back and Bob
    /// earns nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VotingEscrow ve = e.ve();
        MockALCX alcx = e.alcx();
        Distributor distributor = e.distributor();

        vm.expectRevert(bytes("Voting lock must be 1 epoch"));
        e.run();

        // Nothing was locked or paid: no tokenId minted, no ALCX to anyone.
        assertEq(ve.nextTokenId(), 1, "no lock created");
        assertEq(alcx.balanceOf(BOB), 0, "Bob earned nothing");
        assertEq(alcx.balanceOf(ALICE), 0, "run rolled back");
        assertEq(distributor.claimable(1), 0, "nothing claimable");

        // Bob's exact call, on its own, is what reverts.
        uint256 bobNow = NEXT_EPOCH_START - (7 days + 1 seconds);
        vm.expectRevert(bytes("Voting lock must be 1 epoch"));
        ve.createLock(1e18, 7 days + 1 seconds, bobNow);
    }

    /// Asking for a full 2-week _lockDuration at Bob's time does not help either: it
    /// still rounds down to the same boundary, only ~7 days away, so it reverts too.
    /// (A check on _lockDuration alone would accept this lock.)
    function test_patched_twoWeekRequestNearBoundaryStillReverts() public {
        VotingEscrow ve = new VotingEscrow();
        uint256 bobNow = NEXT_EPOCH_START - (7 days + 1 seconds);
        assertEq(((bobNow + 2 weeks) / 1 weeks) * 1 weeks, NEXT_EPOCH_START, "rounds to the boundary");

        vm.expectRevert(bytes("Voting lock must be 1 epoch"));
        ve.createLock(1e18, 2 weeks, bobNow);

        // A 3-week request at the same moment rounds to boundary + 1 week: served 14 days + 1 s.
        uint256 id = ve.createLock(1e18, 3 weeks, bobNow);
        assertEq(ve.unlockTimeOf(id), NEXT_EPOCH_START + 1 weeks, "unlocks one week after the boundary");
        assertGe(ve.unlockTimeOf(id) - bobNow, ve.EPOCH(), "served at least one epoch");
    }

    /// Honest flow: Alice's 2-week lock on a week boundary still passes and earns the
    /// flat 1000 ALCX epoch reward.
    function test_patched_fullEpochLockStillEarnsReward() public {
        MockALCX alcx = new MockALCX();
        VotingEscrow ve = new VotingEscrow();
        Distributor distributor = new Distributor(ve, alcx);

        uint256 aliceNow = NEXT_EPOCH_START - 2 weeks;
        uint256 id = ve.createLock(1e18, 2 weeks, aliceNow);
        assertEq(ve.unlockTimeOf(id), NEXT_EPOCH_START, "unlocks at the boundary");
        assertEq(ve.lockDuration(id), 2 weeks);

        distributor.distributeEpoch(id);
        distributor.claim(id, ALICE);
        assertEq(alcx.balanceOf(ALICE), 1000 ether, "Alice paid the epoch reward");
    }

    /// Property: every lock the patched check accepts lasts at least one epoch, and
    /// every request of EPOCH + WEEK or more is accepted wherever nowTs sits.
    function test_patched_everyAcceptedLockServesAFullEpoch(uint256 nowTs, uint256 dur) public {
        nowTs = bound(nowTs, 1_600_000_000, 2_000_000_000);
        dur = bound(dur, 0, 52 weeks);
        VotingEscrow ve = new VotingEscrow();

        uint256 unlockTime = ((nowTs + dur) / 1 weeks) * 1 weeks;
        if (unlockTime >= nowTs + 2 weeks) {
            uint256 id = ve.createLock(1e18, dur, nowTs);
            assertGe(ve.unlockTimeOf(id) - nowTs, ve.EPOCH(), "served at least one epoch");
        } else {
            vm.expectRevert(bytes("Voting lock must be 1 epoch"));
            ve.createLock(1e18, dur, nowTs);
            assertLt(dur, 3 weeks, "EPOCH + WEEK is always enough");
        }
    }
}
