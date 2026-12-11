// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DToken.transfer always
// reverts, Goat's fix of removing private mode so DToken is never transferable.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/40664-anyone-can-vote-multiple-times-by-using-multiple-addresses-a.sol";

// Patch verification for finding 40664 (one DToken counted as two votes).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40664-anyone-can-vote-multiple-times-by-using-multiple-addresses-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40664PatchTest is Test {
    /// Same attack, patched DToken: the transfer to the second address reverts, so the
    /// whole run() is rolled back and the token is counted at most once.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DToken token = e.token();
        Voting voting = e.voting();
        Votes votes = e.votes();
        assertEq(token.balanceOf(address(e)), 1, "setup: A holds the only DToken");
        assertFalse(token.privateMode(), "setup: private mode off, as in the attack");

        vm.expectRevert(bytes("non-transferable"));
        e.run();

        // Nothing was counted twice: the vote and the counted-vote balance stay at 0,
        // the token never moved and the distributor was never called.
        assertEq(voting.attackerPower(), 0, "attackerPower");
        assertEq(votes.balanceOf(address(voting)), 0, "counted votes");
        assertEq(e.powerAfterSecond(), 0, "second snapshot never taken");
        assertEq(token.balanceOf(address(e)), 1, "A still holds the token");
        assertEq(token.balanceOf(address(e.ally())), 0, "B never received it");
        assertEq(token.totalSupply(), 1, "supply");
        assertEq(e.distributor().calls(), 0, "no transfer hook ran");
        console.log("patched attackerPower after the attack", voting.attackerPower());
    }

    /// Voting still works: each holder's own balance is counted, and a counted token
    /// cannot be handed to another address and counted again.
    function test_patched_eachHolderVotesWithOwnBalanceOnly() public {
        DToken token = new DToken();
        Votes votes = new Votes();
        Voting voting = new Voting(token, votes);
        Ally ally = new Ally();
        token.mint(address(this), 1);
        token.mint(address(ally), 2);

        voting.updatePower(true);
        assertEq(voting.attackerPower(), 1, "A's 1 token is 1 vote");
        assertEq(voting.powerOf(address(this)), 1, "A recorded");

        // The counted token cannot be moved to B, whatever the old flag says.
        token.setPrivateMode(false);
        vm.expectRevert(bytes("non-transferable"));
        token.transfer(address(ally), 1);
        assertEq(token.balanceOf(address(this)), 1, "A keeps the token");

        // B votes with its own 2 tokens: 1 + 2 = 3 votes for 3 tokens.
        ally.vote(voting);
        assertEq(voting.attackerPower(), 3, "3 votes from 3 tokens");
        assertEq(voting.attackerPower(), token.totalSupply(), "votes == supply");
        assertEq(votes.balanceOf(address(voting)), 3, "counted votes");
        console.log("patched votes for supply 3", voting.attackerPower());
    }
}
