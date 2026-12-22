// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the sbfBMX double keeps
// ERC20Snapshot-style balance snapshots, and Voter._tallyAutoVotes takes one snapshot
// on the first batch of an epoch and reads every voter's weight from it. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize.sol";

// Patch verification for finding 62809 (BMX Deli Swap H-2: voting weight double-counted
// when finalization runs in several batches).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize_exp.sol.
//
// Run: forge test --offline -vv
contract VoterDoubleCountPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant VOTER_A = 0x000000000000000000000000000000000000A11A;
    address internal constant VOTER_B = 0x000000000000000000000000000000000000B0Bb;
    address internal constant VOTER_C = 0x000000000000000000000000000000000000C0C0;
    uint256 internal constant EPOCH = 1;
    uint256 internal constant STAKE = 1000 ether;

    /// Same attack, patched Voter: batch 2 reads VOTER_B's balance at the snapshot taken by
    /// batch 1 (zero), so the moved stake is not counted again. The PoC's own
    /// `require(buggyOptionWeight == 2 * STAKE)` then reverts, and no phantom weight is minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = MiniToken(e.markerAddr());
        Voter voter = Voter(e.voterAddr());

        vm.expectRevert(bytes("buggy did not double-count"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no phantom weight recorded at the sink");
        assertEq(e.buggyOptionWeight(), 0, "run() rolled back");
        assertEq(voter.getOptionWeight(EPOCH, 0), 0, "rolled back with the revert");

        // The same sequence driven step by step (no PoC require around it), so the
        // tally's final weight can be read: the 1000e18 stake counts exactly once.
        MiniToken sbf = new MiniToken("Staked BMX", "sbfBMX");
        Voter v = new Voter(address(sbf));
        v.registerAutoVoter(VOTER_A, 0);
        v.registerAutoVoter(VOTER_B, 0);
        sbf.mint(VOTER_A, STAKE);

        assertFalse(v.finalizeEpoch(EPOCH, 1), "batch 1 not finished");
        sbf.move(VOTER_A, VOTER_B, STAKE); // unstake from A, restake to B between batches
        assertTrue(v.finalizeEpoch(EPOCH, 1), "batch 2 finished");

        assertEq(v.getOptionWeight(EPOCH, 0), STAKE, "option weight == real stake, not 2x");
        assertEq(v.userVoteWeight(EPOCH, VOTER_A), STAKE, "A counted at its snapshot balance");
        assertEq(v.userVoteWeight(EPOCH, VOTER_B), 0, "B had nothing at the snapshot");
        assertEq(sbf.balanceOf(VOTER_B), STAKE, "the move itself still went through");
    }

    /// Honest batched finalization still tallies every auto-voter at full weight, balances
    /// changed after the snapshot only count from the next epoch, and token transfers work.
    function test_patched_batchedTallyCountsHonestVoters() public {
        MiniToken sbf = new MiniToken("Staked BMX", "sbfBMX");
        Voter v = new Voter(address(sbf));
        v.registerAutoVoter(VOTER_A, 0);
        v.registerAutoVoter(VOTER_B, 1);
        v.registerAutoVoter(VOTER_C, 0);
        sbf.mint(VOTER_A, 1000 ether);
        sbf.mint(VOTER_B, 500 ether);
        sbf.mint(VOTER_C, 300 ether);

        // epoch 1 in two batches (2 + 1 voters)
        assertFalse(v.finalizeEpoch(EPOCH, 2), "epoch 1 batch 1");
        uint256 snap = v.tallySnapshot(EPOCH);
        assertEq(snap, 1, "snapshot taken on the first batch");
        sbf.mint(VOTER_C, 700 ether); // staked mid-finalization: not part of epoch 1
        assertTrue(v.finalizeEpoch(EPOCH, 2), "epoch 1 batch 2");
        assertEq(v.tallySnapshot(EPOCH), snap, "same snapshot for every batch");

        assertEq(v.getOptionWeight(EPOCH, 0), 1300 ether, "option 0 = A + C at the snapshot");
        assertEq(v.getOptionWeight(EPOCH, 1), 500 ether, "option 1 = B");
        assertEq(sbf.balanceOfAt(VOTER_C, snap), 300 ether, "C at the snapshot");
        assertEq(sbf.balanceOf(VOTER_C), 1000 ether, "C now");

        // plain transfers still work
        vm.prank(VOTER_A);
        assertTrue(sbf.transfer(VOTER_B, 100 ether));
        assertEq(sbf.balanceOf(VOTER_A), 900 ether);
        assertEq(sbf.balanceOf(VOTER_B), 600 ether);

        // epoch 2 takes a fresh snapshot with the new balances, in one batch
        assertTrue(v.finalizeEpoch(2, 10), "epoch 2 in one batch");
        assertEq(v.tallySnapshot(2), 2, "new snapshot for epoch 2");
        assertEq(v.getOptionWeight(2, 0), 1900 ether, "option 0 = A 900 + C 1000");
        assertEq(v.getOptionWeight(2, 1), 600 ether, "option 1 = B 600");
        assertEq(sbf.balanceOfAt(VOTER_A, 1), 1000 ether, "epoch 1 snapshot unchanged");
    }
}
