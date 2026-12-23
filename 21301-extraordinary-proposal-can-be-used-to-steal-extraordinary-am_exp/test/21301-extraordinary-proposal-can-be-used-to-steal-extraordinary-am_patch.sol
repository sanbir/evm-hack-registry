// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): voteExtraordinary
// requires account_ == msg.sender, so a caller counts only its own delegated
// balance (the rule Ajna shipped for TOB-AJNA-6 in ajna-grants commit d4749c5).
// The Exploit contract is unchanged.
import "../patch/src/test/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.sol";

// Patch verification for finding 21301 (extraordinary proposal votes any account).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am_exp.sol.
//
// Run offline: forge test --offline -vv
contract ExtraordinaryProposalPatchTest is Test {
    /// Same attack, patched fund: the vote for Alice fails the
    /// account_ == msg.sender check, so the treasury is not transferred.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        AjnaToken token = exploit.token();
        GrantFund fund = exploit.fund();
        assertEq(token.balanceOf(address(this)), 0, "setup: attacker holds nothing");
        assertEq(token.balanceOf(address(fund)), 250_000_000 ether, "setup: treasury");
        assertEq(token.votes(address(exploit.alice())), 60 ether, "setup: alice delegated");
        assertEq(token.votes(address(exploit.bob())), 40 ether, "setup: bob delegated");

        vm.expectRevert(bytes("account is not caller"));
        exploit.run();

        assertEq(token.balanceOf(address(this)), 0, "attacker still holds nothing");
        assertEq(token.balanceOf(address(fund)), 250_000_000 ether, "treasury intact");
        (uint256 votes, bool executed, address recipient, uint256 amount) = fund.proposals(0);
        assertEq(votes, 0, "no votes recorded");
        assertFalse(executed, "proposal not executed");
        assertEq(recipient, address(0), "no recipient stored");
        assertEq(amount, 0, "no amount stored");
        assertFalse(fund.hasVoted(0, address(exploit.alice())), "alice did not vote");
        assertFalse(fund.hasVoted(0, address(exploit.bob())), "bob did not vote");
        console2.log("attacker", token.balanceOf(address(this)));
        console2.log("treasury", token.balanceOf(address(fund)));
    }

    /// A holder votes only their own delegated balance. The threshold, the
    /// one-vote rule, and execution still work. Voting for someone else does not.
    function test_patched_holderVotesOwnBalanceAndProposalExecutes() public {
        AjnaToken token = new AjnaToken();
        Holder alice = new Holder();
        Holder bob = new Holder();
        GrantFund fund = new GrantFund(token);
        token.mint(address(alice), 60 ether);
        token.mint(address(bob), 40 ether);
        alice.delegateSelf(token);
        bob.delegateSelf(token);
        token.mint(address(fund), 25 ether);

        // Bob's 40 is under the 50% bar (votes * 2 >= 100 ether), so his own
        // vote is counted and execution still reverts.
        uint256 bobId = fund.proposeExtraordinary(address(this), 1 ether);
        vm.prank(address(bob));
        assertEq(fund.voteExtraordinary(address(bob), bobId), 40 ether, "bob casts his own votes");
        assertTrue(fund.hasVoted(bobId, address(bob)), "bob recorded");
        assertFalse(fund.hasVoted(bobId, address(alice)), "alice not voted by bob");
        vm.expectRevert(bytes("threshold"));
        fund.executeExtraordinary(bobId);
        (, bool bobExecuted,,) = fund.proposals(bobId);
        assertFalse(bobExecuted, "under threshold stays unexecuted");

        uint256 id = fund.proposeExtraordinary(address(this), 25 ether);

        // A third party cannot vote Alice's balance, and neither can Bob.
        vm.expectRevert(bytes("account is not caller"));
        fund.voteExtraordinary(address(alice), id);
        vm.expectRevert(bytes("account is not caller"));
        vm.prank(address(bob));
        fund.voteExtraordinary(address(alice), id);
        assertFalse(fund.hasVoted(id, address(alice)), "alice not marked by others");

        // A caller with no delegated votes casts nothing.
        vm.expectRevert(bytes("no votes"));
        fund.voteExtraordinary(address(this), id);

        vm.prank(address(alice));
        uint256 aliceCast = fund.voteExtraordinary(address(alice), id);
        assertEq(aliceCast, 60 ether, "alice casts her own votes");

        vm.expectRevert(bytes("voted"));
        vm.prank(address(alice));
        fund.voteExtraordinary(address(alice), id);

        vm.prank(address(bob));
        assertEq(fund.voteExtraordinary(address(bob), id), 40 ether, "bob casts his own votes on the second proposal");

        (uint256 votes, bool executed, address recipient, uint256 amount) = fund.proposals(id);
        assertEq(votes, 100 ether, "60 + 40, each holder once");
        assertEq(fund.totalVotes(), 140 ether, "40 from bob's proposal plus 100 here");
        assertFalse(executed, "not yet executed");
        assertEq(recipient, address(this), "recipient");
        assertEq(amount, 25 ether, "amount");

        fund.executeExtraordinary(id);
        assertEq(token.balanceOf(address(this)), 25 ether, "grant paid");
        assertEq(token.balanceOf(address(fund)), 0, "fund paid out");
        assertEq(token.balanceOf(address(alice)), 60 ether, "alice tokens stay");
        assertEq(token.balanceOf(address(bob)), 40 ether, "bob tokens stay");
        (, executed,,) = fund.proposals(id);
        assertTrue(executed, "executed");
        console2.log("aliceCast", aliceCast);
        console2.log("paid", token.balanceOf(address(this)));
        console2.log("treasuryLeft", token.balanceOf(address(fund)));
    }
}
