// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingReleaseQueue.compact()
// loops over the absolute indices startIdx..startIdx+length-1 (the `tail` bound of the
// IPC fix, consensus-shipyard/ipc#1333) instead of comparing startIdx with the pending
// count. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom.sol";

// Patch verification for finding 65094 (Recall H-07, compact() loop indexing).
// The control (the releases stay locked on the original code) is the PoC's own test,
// test/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65094PatchTest is Test {
    address internal constant VALIDATOR = address(0xBEEF);

    /// Same run, patched queue: compact() processes the 15 claimable releases at absolute
    /// indices 100..114, so the run's check that nothing was paid fails and the run reverts.
    /// The same state, rebuilt after the revert, pays out all 15 ether.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 100 ether);
        StakingReleaseQueue queue = e.queue();
        MockToken token = e.token();

        vm.expectRevert(bytes("must pay nothing due to bug"));
        e.run();

        // The same state the run builds: startIdx = 100, 15 pending releases at 100..114,
        // all claimable. On the patched code claim() releases every one of them.
        queue.setState(100, 15);
        for (uint16 i = 100; i < 115; i++) {
            queue.writeRelease(i, 0, 1 ether);
        }
        uint256 paid = queue.claim(address(e));

        assertEq(paid, 15 ether, "all 15 claimable releases paid");
        assertEq(token.balanceOf(address(e)), 15 ether, "collateral reached the validator");
        assertEq(queue.claimablePaid(address(e)), 15 ether, "paid recorded");
        assertEq(queue.pendingLength(), 0, "nothing left pending");
        assertEq(queue.startIdx(), 115, "startIdx moved past the processed releases");
        assertEq(queue.releaseAmount(100), 0, "slot 100 cleared");
        assertEq(queue.releaseAmount(114), 0, "slot 114 cleared");
        console2.log("patched claim paid (wei)", paid);
    }

    /// The finding's scenario built only through push(): 115 releases, 100 claimable now.
    /// The first claim leaves startIdx = 100 > length = 15; the later claims still release
    /// the rest, locked releases stay locked until they mature, and new pushes after a
    /// compaction are picked up.
    function test_patched_claimAcrossCompactions() public {
        vm.roll(1000);
        MockToken token = new MockToken();
        StakingReleaseQueue queue = new StakingReleaseQueue(token);

        for (uint256 k = 0; k < 100; k++) {
            queue.push(1000, 1 ether); // claimable now
        }
        for (uint256 k = 0; k < 15; k++) {
            queue.push(1010, 1 ether); // claimable at block 1010
        }

        assertEq(queue.claim(VALIDATOR), 100 ether, "first claim: 100 matured releases");
        assertEq(queue.startIdx(), 100, "startIdx 100");
        assertEq(queue.pendingLength(), 15, "15 pending");

        // Not matured yet: nothing paid, nothing removed.
        assertEq(queue.claim(VALIDATOR), 0, "still locked before block 1010");
        assertEq(queue.pendingLength(), 15, "still 15 pending");

        // A new release pushed after the compaction lands at absolute index 115.
        queue.push(1020, 1 ether);
        assertEq(queue.releaseAmount(115), 1 ether, "pushed at startIdx + length");
        assertEq(queue.pendingLength(), 16, "16 pending");

        vm.roll(1010);
        assertEq(queue.claim(VALIDATOR), 15 ether, "second claim: startIdx 100 > length 16, still paid");
        assertEq(queue.startIdx(), 115, "startIdx 115");
        assertEq(queue.pendingLength(), 1, "1 pending");

        vm.roll(1020);
        assertEq(queue.claim(VALIDATOR), 1 ether, "third claim: the late release");
        assertEq(queue.startIdx(), 116, "startIdx 116");
        assertEq(queue.pendingLength(), 0, "queue empty");
        assertEq(token.balanceOf(VALIDATOR), 116 ether, "every release paid exactly once");

        vm.expectRevert(bytes("NoCollateralToWithdraw"));
        queue.claim(VALIDATOR);
    }
}
