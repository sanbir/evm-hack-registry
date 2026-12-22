// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";

// Patch verification for finding #62256 (Aragon Lock-to-Vote, EarlyExecution).
//
// The fix (patch/fix.diff): LockToVotePlugin._vote no longer executes the proposal
// when an EarlyExecution vote makes it succeed. This mirrors Aragon PR 26, which
// removed the early-execution call from the vote path. The patched copy of the
// synthetic file keeps every contract name, so the Exploit below is the same attack
// the control test (test/62256-..._exp.sol) runs against the original code.
//
// Run: cd 62256-proposals-created-with-voting-mode-earlyexecution-are-vulner_exp && forge test --offline -vv
import {
    Exploit,
    LockToVotePlugin,
    MockToken,
    IMajorityVoting
} from "../patch/src/test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner.sol";

contract EarlyExecutionPatchTest is Test {
    /// Same attack (flashmint -> lockAndVote YES -> unlock -> repay) against the patched plugin.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken reward = e.reward();
        address treasury = address(e.treasury());
        address voter = address(e.voter());
        assertEq(reward.balanceOf(treasury), 5 ether, "pot seeded");

        // The vote no longer executes, so the exploit's own harm check fails.
        vm.expectRevert(bytes("proposal not executed"));
        e.run();

        assertEq(reward.balanceOf(treasury), 5 ether, "treasury keeps its pot");
        assertEq(reward.balanceOf(voter), 0, "flash voter gets nothing");
        assertEq(e.plugin().proposalCount(), 0, "whole run rolled back");
        console.log("treasury REWARD after patched attack:", reward.balanceOf(treasury));
        console.log("voter REWARD after patched attack:", reward.balanceOf(voter));
    }

    /// The same flash vote, run step by step without the exploit's final checks:
    /// the vote is counted, but nothing executes and the treasury keeps the pot.
    function test_patched_flashVoteCountedButNotExecuted() public {
        Exploit e = new Exploit();
        LockToVotePlugin plugin = e.plugin();
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("payout(address,uint256)")), address(e.voter()), 5 ether
        );
        uint256 id = plugin.createProposal(
            LockToVotePlugin.VotingMode.EarlyExecution, 5000, 1, address(e.treasury()), data
        );
        e.voter().attack(id, 10 ether);

        (,, uint256 yes,,,,,,) = plugin.proposals(id);
        assertEq(yes, 10 ether, "YES tallied");
        assertFalse(plugin.isExecuted(id), "not executed in the vote tx");
        assertEq(e.reward().balanceOf(address(e.treasury())), 5 ether, "treasury untouched");
        assertEq(e.reward().balanceOf(address(e.voter())), 0, "voter got nothing");
        assertEq(plugin.locked(address(e.voter())), 0, "flash lock released");
    }

    /// Honest voters: locking, voting YES/NO and unlocking still work and tally correctly.
    function test_patched_lockVoteAndUnlockStillWork() public {
        Exploit e = new Exploit();
        LockToVotePlugin plugin = e.plugin();
        MockToken lockToken = e.lockToken();
        uint256 id = plugin.createProposal(
            LockToVotePlugin.VotingMode.EarlyExecution, 5000, 1, address(e.treasury()), ""
        );

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        lockToken.mint(alice, 7 ether);
        lockToken.mint(bob, 3 ether);

        vm.startPrank(alice);
        lockToken.approve(address(plugin), 7 ether);
        plugin.lockAndVote(id, IMajorityVoting.VoteOption.Yes, 7 ether);
        vm.stopPrank();

        vm.startPrank(bob);
        lockToken.approve(address(plugin), 3 ether);
        plugin.lockAndVote(id, IMajorityVoting.VoteOption.No, 3 ether);
        vm.stopPrank();

        (bool open, bool executed, uint256 yes, uint256 no,,,,,) = plugin.proposals(id);
        assertTrue(open, "still open");
        assertFalse(executed, "not executed");
        assertEq(yes, 7 ether, "yes tally");
        assertEq(no, 3 ether, "no tally");
        assertEq(plugin.votedYes(id, alice), 7 ether, "alice's yes weight");
        assertEq(plugin.locked(alice), 7 ether, "alice locked");
        assertEq(lockToken.balanceOf(address(plugin)), 10 ether, "plugin holds the locks");

        vm.prank(alice);
        plugin.unlock();
        assertEq(lockToken.balanceOf(alice), 7 ether, "alice unlocked");
        assertEq(plugin.locked(alice), 0, "alice lock cleared");
    }
}
