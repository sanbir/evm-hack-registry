// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched ERC20Guild (patch/fix.diff): endProposal counts action 0 and floors
// the execution bar at half of totalLocked. ERC20GuildFixed is unchanged.
// The control is the PoC's own test in
// test/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none_exp.sol.
import "../patch/src/test/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none.sol";

contract VotingTallyZeroActionPatchTest is Test {
    /// Same 29/30 split the attack uses. Action 1 no longer wins, and run()
    /// reverts on its check that the scan omitted the 29 zero-action votes.
    function test_patched_exploitBlocked() public {
        Exploit direct = new Exploit();
        assertEq(direct.guild().executionPercent(), 30, "stored percent");
        assertEq(direct.guild().getVotingPowerForProposalExecution(), 30, "stored bar");
        assertEq(direct.token().balanceOf(address(direct.guild())), 1_000 ether, "treasury seeded");

        direct.guild().seed(direct.PROPOSAL(), 29, 30);
        direct.guild().endProposal(direct.PROPOSAL());

        assertEq(direct.guild().scannedVotes(), 59, "both actions scanned");
        assertEq(direct.guild().omittedZeroVotes(), 29, "action 0 still 29");
        assertEq(direct.guild().winningAction(), 0, "winner stays 0");
        assertEq(direct.guild().winningVotes(), 29, "winning total is the reject votes");
        assertEq(direct.guild().paid(), 0, "no payout");
        assertEq(direct.token().balanceOf(address(direct.sink())), 0, "sink empty");
        assertEq(direct.token().balanceOf(address(direct.guild())), 1_000 ether, "treasury kept");

        emit log_named_uint("scanned", direct.guild().scannedVotes());
        emit log_named_uint("winning", direct.guild().winningAction());
        emit log_named_uint("paid", direct.guild().paid());

        Exploit attack = new Exploit();
        vm.expectRevert(bytes("full total"));
        attack.run();
        assertEq(attack.token().balanceOf(address(attack.sink())), 0, "sink rolled back");
        assertEq(attack.token().balanceOf(address(attack.guild())), 1_000 ether, "guild rolled back");
        assertEq(attack.guild().paid(), 0, "paid rolled back");
    }

    /// A real majority still executes. 40 votes clear the stored 30 bar and
    /// beat action 0, but they are not half of the 100 locked, so they pay nothing.
    /// 60 votes are a majority and still pay the 1000 GUILD.
    function test_patched_majorityStillPays() public {
        Exploit e = new Exploit();

        e.guild().seed(keccak256("short"), 10, 40);
        e.guild().endProposal(keccak256("short"));
        assertEq(e.guild().winningAction(), 0, "40 is not a majority");
        assertEq(e.guild().scannedVotes(), 50, "10 + 40 scanned");
        assertEq(e.guild().paid(), 0, "no payout below half");
        assertEq(e.token().balanceOf(address(e.guild())), 1_000 ether, "treasury held");
        assertEq(e.token().balanceOf(address(e.sink())), 0, "sink unpaid");

        e.guild().seed(keccak256("honest"), 20, 60);
        e.guild().endProposal(keccak256("honest"));
        assertEq(e.guild().winningAction(), 1, "60 wins");
        assertEq(e.guild().winningVotes(), 60, "winning votes");
        assertEq(e.guild().scannedVotes(), 80, "20 + 60 scanned");
        assertEq(e.guild().paid(), 1_000 ether, "payout");
        assertEq(e.token().balanceOf(address(e.sink())), 1_000 ether, "sink paid");
        assertEq(e.token().balanceOf(address(e.guild())), 0, "treasury spent");

        emit log_named_uint("honest winning", e.guild().winningAction());
        emit log_named_uint("honest paid", e.guild().paid());
    }
}
