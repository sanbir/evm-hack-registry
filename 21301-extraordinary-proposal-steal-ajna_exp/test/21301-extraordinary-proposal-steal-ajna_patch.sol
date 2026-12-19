// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): voteExtraordinary
// requires account == msg.sender, the rule Ajna shipped for TOB-AJNA-6 in
// ajna-grants commit d4749c5. Everything else is the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/21301-extraordinary-proposal-steal-ajna.sol";

// Patch verification for finding 21301 (voteExtraordinary trusts a caller-supplied account).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/21301-extraordinary-proposal-steal-ajna_exp.sol.
//
// Run offline: forge test --offline -vv
contract ExtraordinaryProposalPatchTest is Test {
    /// Same attack, patched grant fund: the first vote names a holder who is not
    /// the caller, so it reverts and the 1000 AJNA is not transferred.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ExtraordinaryFunding fund = exploit.grantFund();
        AjnaToken token = exploit.token();
        assertEq(token.balanceOf(address(fund)), 0, "treasury starts empty");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker starts with no AJNA");
        assertEq(exploit.stolen(), 0, "nothing stolen yet");

        vm.expectRevert(bytes("voter must be caller"));
        exploit.run();

        assertEq(exploit.stolen(), 0, "attacker recorded nothing");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker received no AJNA");
        assertEq(token.balanceOf(address(fund)), 0, "treasury mint rolled back");
        assertEq(fund.votingPower(exploit.HOLDER_A()), 0, "holder power rolled back");
        (uint256 votes, bool executed) = fund.proposals(0);
        assertEq(votes, 0, "no votes recorded");
        assertFalse(executed, "proposal not executed");
    }

    /// A holder votes only as themselves. Two holders who pass their own addresses
    /// reach the threshold and the treasury pays the recipient. A caller cannot
    /// cast someone else's vote, and a holder cannot vote twice.
    function test_patched_holdersVoteAsThemselvesAndExecute() public {
        AjnaToken token = new AjnaToken();
        ExtraordinaryFunding fund = new ExtraordinaryFunding(token, 1_000);
        token.mint(address(fund), 1_000);

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        fund.setPower(alice, 600);
        fund.setPower(bob, 400);

        uint256 id = fund.proposeExtraordinary();
        assertEq(id, 0, "first proposal id");

        vm.prank(alice);
        vm.expectRevert(bytes("voter must be caller"));
        fund.voteExtraordinary(bob, id);
        (uint256 votes, bool executed) = fund.proposals(id);
        assertEq(votes, 0, "forged vote not counted");
        assertFalse(fund.voted(id, bob), "bob not marked voted");

        vm.prank(alice);
        assertEq(fund.voteExtraordinary(alice, id), 600, "alice casts her 600");
        (votes, executed) = fund.proposals(id);
        assertEq(votes, 600, "600 recorded");
        assertTrue(fund.voted(id, alice), "alice marked voted");

        vm.prank(bob);
        assertEq(fund.voteExtraordinary(bob, id), 400, "bob casts his 400");
        (votes, executed) = fund.proposals(id);
        assertEq(votes, 1_000, "threshold reached");
        assertFalse(executed, "not executed yet");

        vm.prank(alice);
        vm.expectRevert(bytes("already voted"));
        fund.voteExtraordinary(alice, id);
        (votes, ) = fund.proposals(id);
        assertEq(votes, 1_000, "second vote did not add power");

        address recipient = address(0xBEEF);
        fund.executeExtraordinary(recipient, id);
        assertEq(token.balanceOf(recipient), 1_000, "recipient paid");
        assertEq(token.balanceOf(address(fund)), 0, "treasury empty");
        (, executed) = fund.proposals(id);
        assertTrue(executed, "proposal executed");
    }
}
