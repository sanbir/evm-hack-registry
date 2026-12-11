// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VoteWeighting.removeNominee
// subtracts the removed nominee's slope from pointsSum.slope and zeroes the nominee's slope,
// as Olas now does in removeNominee (autonolas-governance commit a22490e). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo.sol";

// Patch verification for finding 34920 (pointsSum.slope not updated after nominee removal).
// The control (the removed nominee keeps its slope and takes the pot on the original code) is
// the PoC's own test, test/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34920PatchTest is Test {
    bytes32 internal constant BAD = bytes32(uint256(1));
    bytes32 internal constant GOOD = bytes32(uint256(2));

    /// Same run, patched VoteWeighting: after removeNominee the sum slope is 40e18, so the
    /// exploit's check that the stale 140e18 survived fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VoteWeighting w = e.weighting();
        OLAS olas = e.olas();
        address honest = address(e.goodNominee());

        vm.expectRevert(bytes("slope was reduced"));
        e.run();

        // Nothing was paid: the 140 OLAS pot is still in VoteWeighting.
        assertEq(olas.balanceOf(address(w)), 140e18, "pot still in VoteWeighting");
        assertEq(olas.balanceOf(address(e)), 0, "removed nominee's payee got nothing");
        assertEq(olas.balanceOf(honest), 0, "no payout happened");
        assertEq(e.rewardPaid(), 0, "exploit recorded no reward");
        assertEq(w.lastWinner(), bytes32(0), "no winner recorded");
    }

    /// The same flow run by an honest owner on the patched contract: removal drops the sum slope
    /// to the honest 40e18, revoke does not subtract again, and the honest nominee wins the pot.
    function test_patched_removalDropsSlopeAndHonestNomineeWins() public {
        OLAS olas = new OLAS();
        address honest = address(new PatchHonestPayee());
        VoteWeighting w = new VoteWeighting(address(olas), address(this));
        w.addNominee(BAD, address(this));
        w.addNominee(GOOD, honest);
        olas.mint(address(w), 140e18);

        w.vote(BAD, 100e18, 100e18);
        w.vote(GOOD, 40e18, 40e18);
        (uint256 biasBefore, uint256 slopeBefore) = w.pointsSum();
        assertEq(biasBefore, 140e18, "sum bias before removal");
        assertEq(slopeBefore, 140e18, "sum slope before removal");

        w.removeNominee(BAD);
        (uint256 sumBias, uint256 sumSlope) = w.pointsSum();
        assertEq(sumBias, 40e18, "sum bias is the honest vote");
        assertEq(sumSlope, 40e18, "sum slope is the honest vote");
        (uint256 badBias, uint256 badSlope) = w.pointsWeight(BAD);
        assertEq(badBias, 0, "removed nominee bias zeroed");
        assertEq(badSlope, 0, "removed nominee slope zeroed");
        assertEq(w.lastPower(), 100e18, "removed slope recorded");

        // Revoke only clears the voter's own record; the sum is not reduced a second time.
        w.revokeRemovedNomineeVotingPower(BAD);
        assertEq(w.votedSlope(address(this), BAD), 0, "voter record cleared");
        (, sumSlope) = w.pointsSum();
        assertEq(sumSlope, 40e18, "no double subtraction on revoke");

        uint256 power = w.payout();
        assertEq(power, 40e18, "payout power is the honest 40e18");
        assertEq(w.lastWinner(), GOOD, "honest nominee wins");
        assertEq(olas.balanceOf(honest), 140e18, "pot paid to the honest nominee");
        assertEq(olas.balanceOf(address(this)), 0, "removed nominee is paid 0");
        emit log_named_uint("patched power", power);
        emit log_named_uint("honest paid", olas.balanceOf(honest));
    }

    /// The sum is corrected at removal time, so it no longer depends on every voter of the
    /// removed nominee calling revoke (the gap left by the 2024 revoke-only mitigation).
    function test_patched_sumCorrectWithoutRevoke() public {
        OLAS olas = new OLAS();
        VoteWeighting w = new VoteWeighting(address(olas), address(this));
        w.addNominee(BAD, address(this));
        w.addNominee(GOOD, address(0xBEEF));

        address voter2 = address(0xA11CE);
        w.vote(BAD, 60e18, 60e18);
        vm.prank(voter2);
        w.vote(BAD, 40e18, 40e18);
        w.vote(GOOD, 25e18, 25e18);

        w.removeNominee(BAD);
        (uint256 sumBias, uint256 sumSlope) = w.pointsSum();
        assertEq(sumBias, 25e18, "bias: only the honest vote remains");
        assertEq(sumSlope, 25e18, "slope: only the honest vote remains, nobody revoked");

        // Voting still works after a removal and adds on top of the corrected sum.
        w.vote(GOOD, 5e18, 5e18);
        (, sumSlope) = w.pointsSum();
        assertEq(sumSlope, 30e18, "later vote adds to the corrected sum");

        // A late revoke by the second voter leaves the sum alone.
        vm.prank(voter2);
        w.revokeRemovedNomineeVotingPower(BAD);
        (, sumSlope) = w.pointsSum();
        assertEq(sumSlope, 30e18, "late revoke does not change the sum");
    }
}

contract PatchHonestPayee {}
