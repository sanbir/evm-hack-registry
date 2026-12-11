// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Votes._delegate() now
// rejects delegatee == address(0), the fix Revolution shipped in VotesUpgradeable.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/30091-h-04-malicious-delegatees-can-block-delegators-from-redelega.sol";

// Patch verification for finding 30091 (H-04, Revolution Protocol): a delegatee could
// call delegate(address(0)) repeatedly to drain the vote checkpoint that also holds
// its delegators' votes, freezing their redelegation and NFT transfers.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30091-h-04-malicious-delegatees-can-block-delegators-from-redelega_exp.sol.
//
// Run: cd 30091-h-04-malicious-delegatees-can-block-delegators-from-redelega_exp && forge test --offline -vv
contract DelegateBlockPatchTest is Test {
    /// Same attack, patched token: the attacker's first delegate(address(0)) reverts,
    /// so the shared checkpoint is never drained and run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ERC721Checkpointable token = exploit.token();
        Actor user = exploit.user();
        Actor attacker = exploit.attacker();

        vm.expectRevert(bytes("Votes: cannot delegate to zero address"));
        exploit.run();

        // run() was rolled back: both sides still hold their own votes.
        assertEq(token.getVotes(address(user)), 2, "user votes intact");
        assertEq(token.getVotes(address(attacker)), 1, "attacker votes intact");

        // Replay the attack step by step outside run(): the user delegates to the
        // attacker, the attacker's delegate(address(0)) is rejected every time.
        user.doDelegate(token, address(attacker));
        assertEq(token.getVotes(address(attacker)), 3, "attacker holds 1 own + 2 delegated");

        vm.expectRevert(bytes("Votes: cannot delegate to zero address"));
        attacker.doDelegate(token, address(0));
        vm.expectRevert(bytes("Votes: cannot delegate to zero address"));
        attacker.doDelegate(token, address(0));
        assertEq(token.getVotes(address(attacker)), 3, "checkpoint not drained");

        // The attacker moves its own NFT away (as in the original run).
        attacker.doTransfer(token, address(0xCAFE), exploit.tokenAttacker0());
        assertEq(token.getVotes(address(attacker)), 2, "only the user's 2 delegated votes remain");

        // HARM avoided: the user can still redelegate back to itself ...
        user.doDelegate(token, address(user));
        assertEq(token.getVotes(address(user)), 2, "user redelegated its 2 votes");
        assertEq(token.getVotes(address(attacker)), 0, "attacker checkpoint emptied correctly");

        // ... and still transfer its own NFTs.
        user.doTransfer(token, address(0xBEEF), exploit.tokenUser0());
        assertEq(token.ownerOf(exploit.tokenUser0()), address(0xBEEF), "user NFT transferred");
        assertEq(token.getVotes(address(user)), 1, "user keeps 1 vote for its remaining NFT");
    }

    /// Honest flows still work on the patched token: delegate, redelegate, self-delegate
    /// (a no-op for votes), mint and transfer move votes correctly.
    function test_patched_delegateRedelegateAndTransferStillWork() public {
        ERC721Checkpointable tok = new ERC721Checkpointable();
        address userEOA = address(0x1234);
        address delegateA = address(0x5555);
        address delegateB = address(0x6666);

        tok.mint(userEOA);
        tok.mint(userEOA);
        assertEq(tok.getVotes(userEOA), 2, "minted votes count for the holder without self-delegating");

        vm.prank(userEOA);
        tok.delegate(delegateA);
        assertEq(tok.getVotes(delegateA), 2);
        assertEq(tok.getVotes(userEOA), 0);

        vm.prank(userEOA);
        tok.delegate(delegateB);
        assertEq(tok.getVotes(delegateB), 2);
        assertEq(tok.getVotes(delegateA), 0);

        // Transfer moves the vote off the current delegate.
        vm.prank(userEOA);
        tok.transferFrom(userEOA, address(0x7777), 0);
        assertEq(tok.ownerOf(0), address(0x7777));
        assertEq(tok.getVotes(delegateB), 1);
        assertEq(tok.getVotes(address(0x7777)), 1);

        // Delegating back to oneself works, and repeating it is a true no-op.
        vm.prank(userEOA);
        tok.delegate(userEOA);
        vm.prank(userEOA);
        tok.delegate(userEOA);
        assertEq(tok.getVotes(userEOA), 1);
        assertEq(tok.getVotes(delegateB), 0);
        assertEq(tok.delegates(userEOA), userEOA);

        // Only delegating to address(0) is rejected.
        vm.prank(userEOA);
        vm.expectRevert(bytes("Votes: cannot delegate to zero address"));
        tok.delegate(address(0));
    }
}
