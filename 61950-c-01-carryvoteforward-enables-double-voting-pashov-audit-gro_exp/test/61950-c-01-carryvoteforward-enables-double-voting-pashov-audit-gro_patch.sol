// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): carryVoteForward()
// sets period[nextPeriod].voted[_tokenId] = true, as Pashov C-01 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro.sol";

// Patch verification for finding 61950 (carryVoteForward enables double voting).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61950PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant W = 100e18;

    /// Same attack, patched Voter: carryVoteForward marks the token voted, so the
    /// run's check that it is still unvoted reverts and the gauge never records 2W.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = e.marker();
        Voter voter = e.vuln();
        address gaugeAddr = e.gaugeAddr();

        vm.expectRevert(bytes("unexpectedly marked voted"));
        e.run();

        // The run was rolled back: no double-counted weight marked, gauge empty.
        assertEq(marker.balanceOf(SINK), 0, "nothing marked");
        assertEq(e.gaugeVotesAfter(), 0, "run did not finish");
        assertEq(e.doubleCounted(), 0, "no double count stored");
        assertEq(voter.gaugeVotes(1, gaugeAddr), 0, "gauge votes rolled back");
        console2.log("patched sink dVOTE", marker.balanceOf(SINK));
        console2.log("patched gaugeVotes period 1", voter.gaugeVotes(1, gaugeAddr));
    }

    /// Honest carry-forward still recasts the previous period's weight, marks the
    /// token voted, and VotingEscrow.split reverts. A fresh token can still vote.
    function test_patched_carryVoteForwardMarksVotedAndBlocksSplit() public {
        Voter voter = new Voter();
        VotingEscrow ve = new VotingEscrow(address(voter));
        address pool = address(0xdEAD);
        address gaugeAddr = address(0xBEEF);
        voter.setGauge(pool, gaugeAddr);

        uint256 tokenId = ve.mint(W);
        voter.seedFromPeriod(0, tokenId, pool, W);
        voter.carryVoteForward(tokenId, 0);

        assertTrue(voter.checkPeriodVoted(1, tokenId), "marked voted");
        assertEq(voter.gaugeVotes(1, gaugeAddr), W, "carried weight");

        vm.expectRevert(bytes("Voted"));
        ve.split(tokenId);

        uint256 tokenId2 = ve.mint(W / 2);
        address[] memory pools = new address[](1);
        pools[0] = pool;
        uint256[] memory weights = new uint256[](1);
        weights[0] = W / 2;
        voter.vote(tokenId2, pools, weights);

        assertTrue(voter.checkPeriodVoted(1, tokenId2), "fresh token voted");
        assertEq(voter.gaugeVotes(1, gaugeAddr), W + W / 2, "honest votes add");
        console2.log("honest gaugeVotes", voter.gaugeVotes(1, gaugeAddr));
    }
}
