// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardStream._scan counts a
// finished distribution only while it extends the contiguous completed prefix that starts
// at the cursor, so updateReward never moves lastProcessedDistributionIndex past an
// unfinished distribution. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Exploit, Token, RewardStream} from
    "../patch/src/test/66589-h-01-lastprocesseddistributionindex-can-skip-unfinished-olde.sol";

// Patch verification for finding 66589 (Regnum Aurum H-01).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66589-h-01-lastprocesseddistributionindex-can-skip-unfinished-olde_exp.sol.
//
// Run offline: forge test -vv
contract Finding66589PatchTest is Test {
    uint256 internal constant WEEK = 7 days;

    /// Same attack, patched stream: after the first update the cursor is still on the
    /// unfinished D0, so run()'s "cursor skipped" check fails and the whole run reverts.
    /// Replaying the same steps by hand shows D0's remaining 300 RWD stays claimable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        RewardStream stream = e.stream();

        vm.expectRevert(bytes("cursor skipped"));
        e.run();

        // Same queue, same timestamp, same two updates, done step by step.
        token.mint(address(stream), e.D0() + e.D1());
        stream.addDistribution(4, 0, e.D0());
        stream.addDistribution(1, 0, e.D1());

        uint256 first = stream.updateReward(address(e));
        assertEq(first, 200 ether, "same vested slice is paid");
        assertEq(stream.epochsClaimed(address(e), 0), 1, "D0 at 1 of 4 epochs");
        assertEq(stream.epochsClaimed(address(e), 1), 1, "D1 finished");
        assertEq(stream.lastProcessedDistributionIndex(address(e)), 0, "cursor stays on unfinished D0");

        uint256 second = stream.updateReward(address(e));
        assertEq(second, 0, "nothing more vested yet");
        assertEq(stream.lastProcessedDistributionIndex(address(e)), 0, "cursor still on D0");
        assertEq(stream.stranded(address(e)), 0, "nothing is behind the cursor");
        assertEq(token.balanceOf(address(stream)), 300 ether, "D0 remainder still in the stream");

        // The remaining epochs of D0 vest and are paid out in full.
        vm.warp(block.timestamp + 3 * WEEK);
        assertEq(stream.claimable(address(e)), 300 ether, "D0 epochs 2-4 visible to claimable");
        uint256 rest = stream.updateReward(address(e));
        assertEq(rest, 300 ether, "D0 epochs 2-4 paid");
        assertEq(token.balanceOf(address(e)), 500 ether, "user receives all 500 RWD");
        assertEq(token.balanceOf(address(stream)), 0, "nothing stranded");
        assertEq(stream.lastProcessedDistributionIndex(address(e)), 2, "cursor passes both once finished");
    }

    /// Honest flows: the cursor still advances over a finished prefix (here a short stream
    /// queued before a long one), a later partial update pays the right amounts, and an
    /// already-finished row behind a gap is skipped without moving the cursor.
    function test_patched_cursorAdvancesOverCompletedPrefix() public {
        vm.warp(1);
        Token token = new Token();
        RewardStream stream = new RewardStream(token);
        token.mint(address(stream), 700 ether);
        stream.addDistribution(1, 0, 100 ether); // D0: finishes in epoch 1
        stream.addDistribution(4, 0, 400 ether); // D1: 4 epochs
        stream.addDistribution(1, 0, 200 ether); // D2: finishes in epoch 1, behind D1

        uint256 paid = stream.updateReward(address(this));
        assertEq(paid, 100 ether + 100 ether + 200 ether, "epoch 1 of every stream");
        assertEq(stream.lastProcessedDistributionIndex(address(this)), 1, "cursor passes finished D0 only");
        assertEq(stream.stranded(address(this)), 0, "nothing unfinished behind the cursor");

        vm.warp(block.timestamp + WEEK);
        assertEq(stream.claimable(address(this)), 100 ether, "epoch 2 of D1");
        paid = stream.updateReward(address(this));
        assertEq(paid, 100 ether, "epoch 2 of D1 paid, finished D2 not paid twice");
        assertEq(stream.lastProcessedDistributionIndex(address(this)), 1, "D1 still unfinished");

        vm.warp(block.timestamp + 2 * WEEK);
        paid = stream.updateReward(address(this));
        assertEq(paid, 200 ether, "epochs 3-4 of D1");
        assertEq(stream.lastProcessedDistributionIndex(address(this)), 3, "cursor passes D1 and D2 together");
        assertEq(token.balanceOf(address(this)), 700 ether, "every distribution paid in full");
        assertEq(token.balanceOf(address(stream)), 0, "stream emptied");
    }
}
