// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when moveToken reuses the
// checkpoint already written in this block, it no longer copies the stored token ids onto
// that same list; it adds only the moved tokenId, and an id already in the list is not
// stored again. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/58015-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa.sol";

// Patch verification for finding 58015 (KittenSwap H-04, duplicate tokenId in the
// same-block delegate checkpoint). The control (the attack succeeds on the original code)
// is the PoC's own test, test/58015-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa_exp.sol.
//
// Run: forge test --offline -vv
contract DuplicateVotePatchTest is Test {
    /// Same attack, patched escrow: the second same-block move no longer duplicates token 7,
    /// so voting power stays 1 and the run's own `require(power == 2)` reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        VotingEscrow escrow = e.escrow();

        vm.expectRevert(bytes("voting power is not 2"));
        e.run();

        // The whole run is rolled back: no reward left the escrow, no inflated list exists.
        assertEq(token.balanceOf(address(e)), 0, "voter got nothing");
        assertEq(escrow.votes(address(e)), 0, "no votes recorded");
        assertEq(escrow.rewardPaid(), 0, "nothing paid");
    }

    /// The same two moves outside the exploit's all-or-nothing run: token 7 is stored once,
    /// power is 1 and the claim pays the fair 100.
    function test_patched_sameBlockRepeatMoveStoresIdOnce() public {
        MockToken token = new MockToken();
        VotingEscrow escrow = new VotingEscrow(address(token));
        token.mint(address(escrow), 200 ether);

        escrow.moveToken(address(this), 7);
        escrow.moveToken(address(this), 7);

        assertEq(escrow.votes(address(this)), 1, "power stays 1");
        assertEq(escrow.tokenAt(address(this), 0), 7, "id0");
        assertEq(escrow.tokenAt(address(this), 1), 0, "no duplicate slot");
        assertEq(escrow.claim(address(this)), 100 ether, "fair reward");
        assertEq(token.balanceOf(address(this)), 100 ether, "voter holds 100");
        assertEq(token.balanceOf(address(escrow)), 100 ether, "escrow keeps the other 100");
    }

    /// Delegation still works: two different tokens moved in the same block are both counted
    /// (the same-block checkpoint is updated, not replaced), and a later block opens a new one.
    function test_patched_twoTokensSameBlockBothCount() public {
        MockToken token = new MockToken();
        VotingEscrow escrow = new VotingEscrow(address(token));
        token.mint(address(escrow), 300 ether);

        escrow.moveToken(address(this), 7);
        escrow.moveToken(address(this), 8);

        assertEq(escrow.votes(address(this)), 2, "two distinct ids, power 2");
        assertEq(escrow.tokenAt(address(this), 0), 7, "id0");
        assertEq(escrow.tokenAt(address(this), 1), 8, "id1");
        assertEq(escrow.numCheckpoints(address(this)), 1, "same-block writes share one checkpoint");
        assertEq(escrow.claim(address(this)), 200 ether, "two votes pay 200");

        vm.warp(block.timestamp + 1);
        escrow.moveToken(address(this), 9);
        assertEq(escrow.numCheckpoints(address(this)), 2, "a new block opens a new checkpoint");
        assertEq(escrow.checkpointTs(address(this)), block.timestamp, "stamped with the new block");
    }
}
