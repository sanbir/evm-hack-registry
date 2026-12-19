// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _handleVotesOverrides
// subtracts a delegator's weight only when the delegate is a transcoder, the check
// Code4rena H-02 recommends. Everything else is the vulnerable file, including Exploit.
import "../patch/src/test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.sol";

// Patch verification for finding 27048 (non-transcoder vote override).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc_exp.sol.
//
// Run offline: forge test --offline -vv
contract LivepeerNonTranscoderOverridePatchTest is Test {
    /// Same attack, patched governor: For is not reduced, so the exploit's require
    /// that it fell by Bob's 1000 reverts and the proposal tally stays empty.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        BondingVotesGovernor gov = exp.gov();
        uint256 proposal = exp.PROPOSAL();

        (uint256 against0, uint256 for0, uint256 abstain0) = gov.tallies(proposal);
        assertEq(for0, 0, "setup for");
        assertEq(against0, 0, "setup against");
        assertEq(abstain0, 0, "setup abstain");
        assertEq(gov.getVotes(exp.carol()), 5000, "carol stake");
        assertEq(gov.getVotes(exp.alice()), 100, "alice own stake");
        assertEq(gov.getVotes(exp.bob()), 1000, "bob own stake");
        assertFalse(gov.isTranscoder(exp.alice()), "alice demoted");

        vm.expectRevert(bytes("for reduced by ungranted weight"));
        exp.run();

        (uint256 against1, uint256 for1, uint256 abstain1) = gov.tallies(proposal);
        assertEq(for1, 0, "for not committed");
        assertEq(against1, 0, "against not committed");
        assertEq(abstain1, 0, "abstain not committed");
        assertEq(gov.getVotes(exp.carol()), 5000, "carol stake kept");
        assertEq(gov.getVotes(exp.alice()), 100, "alice stake kept");
        assertEq(gov.getVotes(exp.bob()), 1000, "bob stake kept");
        emit log_named_uint("for after revert", for1);
        emit log_named_uint("against after revert", against1);
    }

    /// Bob can still vote Against with his own stake. For stays 5100: his 1000 was
    /// never in Alice's tally, so it is not removed from anyone else's For votes.
    function test_patched_nonTranscoderKeepsOthersFor() public {
        BondingVotesGovernor g = new BondingVotesGovernor();
        address carol = address(0xCA201);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        g.bond(carol, 5000, carol);
        g.bond(alice, 100, alice);
        g.demoteTranscoder(alice);
        g.bond(bob, 1000, alice);

        assertEq(g.getVotes(carol), 5000, "carol");
        assertEq(g.getVotes(alice), 100, "alice own stake only");
        assertEq(g.getVotes(bob), 1000, "bob own stake");
        assertFalse(g.isTranscoder(alice), "alice not transcoder");

        g.castVote(1, carol, VoteType.For);
        g.castVote(1, alice, VoteType.For);
        (, uint256 forAfterAlice,) = g.tallies(1);
        assertEq(forAfterAlice, 5100, "for after alice");

        g.castVote(1, bob, VoteType.Against);
        (uint256 againstAfterBob, uint256 forAfterBob, uint256 abstainAfterBob) = g.tallies(1);
        assertEq(forAfterBob, 5100, "for not reduced");
        assertEq(againstAfterBob, 1000, "bob against counted");
        assertEq(abstainAfterBob, 0, "no abstain");
        emit log_named_uint("for stays", forAfterBob);
        emit log_named_uint("against", againstAfterBob);
    }

    /// When the delegate is a transcoder, the override still moves only the weight
    /// that getVotes already counted in the transcoder's delegatedAmount.
    function test_patched_transcoderOverrideStillFair() public {
        BondingVotesGovernor g = new BondingVotesGovernor();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        g.bond(alice, 100, alice);
        g.bond(bob, 1000, alice);
        assertTrue(g.isTranscoder(alice), "alice transcoder");
        assertEq(g.getVotes(alice), 1100, "delegatedAmount");
        assertEq(g.getVotes(bob), 1000, "bob own stake");

        g.castVote(1, alice, VoteType.For);
        (, uint256 for1,) = g.tallies(1);
        assertEq(for1, 1100, "transcoder votes full delegated amount");

        g.castVote(1, bob, VoteType.Against);
        (uint256 against2, uint256 for2,) = g.tallies(1);
        assertEq(for2, 100, "override leaves alice self-stake");
        assertEq(against2, 1000, "bob against");
        emit log_named_uint("for after fair override", for2);
        emit log_named_uint("against after fair override", against2);
    }
}
