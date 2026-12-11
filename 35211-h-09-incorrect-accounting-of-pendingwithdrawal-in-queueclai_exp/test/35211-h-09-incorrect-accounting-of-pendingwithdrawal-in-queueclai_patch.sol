// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool._updatePendingWithdrawalWithQueue
// accumulates `_pendingWithdrawal[secondIdx] += pendingForQueue` instead of overwriting it, the
// fix Gondi shipped for C4 2024-04 H-09. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.sol";

// Patch verification for finding 35211 (Gondi H-09, `=` instead of `+=` in queueClaimAll).
// The control (the overwrite happens on the original code) is the PoC's own test,
// test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai_exp.sol.
//
// Run offline: forge test --offline -vv
contract PendingWithdrawalPatchTest is Test {
    /// Same run, patched Pool: queue 2 receives both 50e18 shares (100e18), so the exploit's
    /// check that only the last write survived fails and nothing is lost.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Pool pool = exp.pool();

        vm.expectRevert(bytes("only last write kept"));
        exp.run();

        // The run was rolled back: no shortfall recorded.
        assertEq(exp.lost(), 0, "no loss recorded");
        assertEq(exp.actualQ2(), 0, "run rolled back");

        // The same state the exploit builds, claimed on the patched Pool: queue 2 gets
        // 50e18 from queue 0 and 50e18 from queue 1, the full 100e18.
        pool.setQueueFraction(2, exp.FRAC_Q2());
        pool.setTotalReceived(0, exp.RECEIVED_0());
        pool.setTotalReceived(1, exp.RECEIVED_1());
        pool.queueClaimAll(exp.PENDING_Q());

        assertEq(pool.pendingAt(2), 100e18, "queue 2 keeps both contributions");
        assertEq(pool.getTotalReceived(0), 0, "queue 0 received cleared");
        assertEq(pool.getTotalReceived(1), 0, "queue 1 received cleared");
        console2.log("patched pending[2]");
        console2.log(pool.pendingAt(2));
    }

    /// The patched claim still splits each source correctly: one source gives exactly the
    /// amounts the original code gave, two sources add up per destination queue, and a
    /// second claim finds nothing left to distribute.
    function test_patched_queueClaimAccumulatesEverySource() public {
        // One source: identical to the original code's result.
        Pool single = new Pool();
        single.setQueueFraction(1, 0.4e18);
        single.setQueueFraction(2, 0.5e18);
        single.setTotalReceived(0, 100e18);
        single.queueClaimAll(2);
        assertEq(single.pendingAt(0), 0, "single: q0");
        assertEq(single.pendingAt(1), 40e18, "single: q1 = 40% of 100");
        assertEq(single.pendingAt(2), 30e18, "single: q2 = 50% of the remaining 60");

        // Two sources: queue 0 receives 100e18, queue 1 receives 60e18.
        Pool pool = new Pool();
        pool.setQueueFraction(1, 0.4e18);
        pool.setQueueFraction(2, 0.5e18);
        pool.setTotalReceived(0, 100e18);
        pool.setTotalReceived(1, 60e18);
        pool.queueClaimAll(2);
        // q0 -> q1: 40, q2: 30. q1 -> q1: 24, q2: 18.
        assertEq(pool.pendingAt(1), 64e18, "q1 = 40 + 24");
        assertEq(pool.pendingAt(2), 48e18, "q2 = 30 + 18");
        assertEq(pool.getTotalReceived(0), 0, "q0 cleared");
        assertEq(pool.getTotalReceived(1), 0, "q1 cleared");

        // Nothing is distributed twice.
        pool.queueClaimAll(2);
        assertEq(pool.pendingAt(1), 0, "second claim: q1");
        assertEq(pool.pendingAt(2), 0, "second claim: q2");
    }
}
