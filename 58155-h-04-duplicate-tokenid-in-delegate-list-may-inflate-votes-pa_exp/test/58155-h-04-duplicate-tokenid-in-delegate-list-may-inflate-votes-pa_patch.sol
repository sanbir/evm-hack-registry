// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow._moveAllDelegates
// snapshots the old tokenId list into memory, clears the checkpoint it writes before
// rebuilding it, and sets numCheckpoints to the written index + 1. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, VotingEscrow, MarkerToken} from
    "../patch/src/test/58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa.sol";

// Patch verification for KittenSwap finding 58155 (H-04, same-block delegate moves).
// The control (the attack bricks the second delegation on the original code) is the
// PoC's own test, test/58155-h-04-duplicate-tokenid-in-delegate-list-may-inflate-votes-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58155PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant DELEGATEE = address(0xDE1E);
    address internal constant DELEGATOR_A = address(0xA11CE);
    address internal constant DELEGATOR_B = address(0xB0B2);

    /// Same attack, patched escrow: the second same-block delegation no longer runs out
    /// of gas, so the run's own `require(secondMoveReverted)` fails and everything rolls back.
    /// Replaying the attack's two calls (same 12M gas cap) shows both delegations apply.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VotingEscrow ve = e.ve();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("second same-block delegation did NOT revert (no DoS)"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no bricked-vote marker at SINK");
        assertEq(ve.getVotes(DELEGATEE), 0, "run rolled back");

        // The attack's two calls, made directly: both succeed in the same block.
        ve.delegateAll(DELEGATOR_A, address(0), DELEGATEE);
        assertEq(ve.getVotes(DELEGATEE), 1, "first delegation registered 1 vote");
        (bool ok, ) = address(ve).call{gas: 12_000_000}(
            abi.encodeWithSelector(ve.delegateAll.selector, DELEGATOR_B, address(0), DELEGATEE)
        );
        assertTrue(ok, "second same-block delegation succeeds");
        emit log_named_uint("delegatee votes after 2nd same-block delegation", ve.getVotes(DELEGATEE));
        assertEq(ve.getVotes(DELEGATEE), 2, "both tokenIds counted once");
        assertEq(ve.numCheckpoints(DELEGATEE), 1, "same-block moves share one checkpoint");
    }

    /// The finding's scenario: several moves in one block keep both lists exact (the
    /// moved id leaves the source, the destination holds each id once, the checkpoint
    /// count does not grow), and a move in a later block still opens a new checkpoint.
    function test_patched_sameBlockRedelegationKeepsListsExact() public {
        VotingEscrow ve = new VotingEscrow();
        address alice = address(0xA1);
        address bob = address(0xB0);
        ve.registerOwner(DELEGATOR_A, 1);
        ve.registerOwner(DELEGATOR_B, 2);

        // Block T: A and B both delegate to alice, then A moves to bob.
        ve.delegateAll(DELEGATOR_A, address(0), alice);
        ve.delegateAll(DELEGATOR_B, address(0), alice);
        assertEq(ve.getVotes(alice), 2, "alice holds tokens 1 and 2");
        ve.delegateAll(DELEGATOR_A, alice, bob);
        assertEq(ve.getVotes(alice), 1, "token 1 removed from alice's latest checkpoint");
        assertEq(ve.getVotes(bob), 1, "bob holds token 1 once");
        assertEq(ve.numCheckpoints(alice), 1, "alice: one checkpoint this block");
        assertEq(ve.numCheckpoints(bob), 1, "bob: one checkpoint this block");

        // Later block: B moves from alice to bob -> new checkpoints on both sides.
        vm.warp(block.timestamp + 1);
        ve.delegateAll(DELEGATOR_B, alice, bob);
        assertEq(ve.getVotes(alice), 0, "alice emptied");
        assertEq(ve.getVotes(bob), 2, "bob holds tokens 1 and 2");
        assertEq(ve.numCheckpoints(alice), 2, "alice: new checkpoint in the new block");
        assertEq(ve.numCheckpoints(bob), 2, "bob: new checkpoint in the new block");
    }
}
