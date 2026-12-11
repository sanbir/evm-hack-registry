// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// OperatorRegistry.reportOutOfOrderValidatorExits() now loads the utilization heap,
// records the exits, re-orders the operator with updateUtilizationByID() and stores
// the heap, the fix Rio Network shipped (rio-org/rio-sherlock-audit PR #10).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/30902-h-7-reportoutofordervalidatorexits-does-not-updates-the-heap.sol";

// Patch verification for finding 30902 (H-7, reportOutOfOrderValidatorExits does not
// update the heap order). The control (the attack succeeds on the original code) is
// the PoC's own test, test/30902-h-7-reportoutofordervalidatorexits-does-not-updates-the-heap_exp.sol.
//
// Run offline: forge test --offline -vv
contract HeapReorderedPatchTest is Test {
    using OperatorUtilizationHeap for OperatorUtilizationHeap.Data;

    /// Same attack, patched registry: after the out-of-order exit report the heap no
    /// longer names the fully-exited operator 2 as max, so the Exploit's own
    /// `require(staleHeap.getMax().id == 2, ...)` fails and run() reverts. Replaying the
    /// same two calls outside the Exploit shows the withdrawal is now fully served.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        OperatorRegistry registry = exploit.registry();

        vm.expectRevert(bytes("VULN: heap still reports the fully-exited operator 2 as max"));
        exploit.run();

        // The same sequence the Exploit runs: operator 2 exits all 15 validators out of
        // order, then a withdrawal needs 3 deposits deallocated.
        registry.reportOutOfOrderValidatorExits(2, 0, 15);

        OperatorUtilizationHeap.Data memory heap = registry.getOperatorUtilizationHeapForETH();
        assertEq(heap.getMax().id, 1, "heap max is operator 1 (5%), the only operator with active deposits");
        assertEq(heap.getMin().id, 2, "heap min is the fully-exited operator 2 (0%)");

        uint256 deallocated = registry.deallocateETHDeposits(3);
        assertEq(deallocated, 3, "withdrawal fully served, not frozen at 0");

        (,, uint40 op1Exited) = registry.validatorDetails(1);
        assertEq(op1Exited, 3, "operator 1's active deposits serve the withdrawal");
        (,, uint40 op2Exited) = registry.validatorDetails(2);
        assertEq(op2Exited, 15, "operator 2 unchanged after its out-of-order exit");
    }

    /// Partial out-of-order exits keep the heap ordered: reporting 12 of operator 2's 15
    /// validators (15% -> 3%) moves operator 1 (5%) to the top, and deallocation drains
    /// operators in utilization order across both.
    function test_patched_partialExitReordersHeapAndDeallocationWorks() public {
        OperatorRegistry registry = new OperatorRegistry();
        registry.addOperator(1, 100, 5);
        registry.addOperator(2, 100, 15);
        registry.initializeHeap();

        OperatorUtilizationHeap.Data memory heap = registry.getOperatorUtilizationHeapForETH();
        assertEq(heap.getMax().id, 2, "baseline max operator 2 (15%)");

        registry.reportOutOfOrderValidatorExits(2, 0, 12);
        (,, uint40 op2Exited) = registry.validatorDetails(2);
        assertEq(op2Exited, 12, "exits recorded");

        heap = registry.getOperatorUtilizationHeapForETH();
        assertEq(heap.getMax().id, 1, "operator 1 (5%) is now the most utilized");
        assertEq(heap.getMax().utilization, 5e16, "max utilization 5%");
        assertEq(heap.getMin().id, 2, "operator 2 (3%) is now the least utilized");
        assertEq(heap.getMin().utilization, 3e16, "min utilization 3%");

        // 8 deposits = all 5 + 3 remaining: both operators end fully exited.
        uint256 deallocated = registry.deallocateETHDeposits(8);
        assertEq(deallocated, 8, "all 8 remaining active deposits deallocated");
        (,, uint40 op1Exited) = registry.validatorDetails(1);
        (,, op2Exited) = registry.validatorDetails(2);
        assertEq(op1Exited, 5, "operator 1 fully exited");
        assertEq(op2Exited, 15, "operator 2 fully exited");
    }

    /// Without any out-of-order exit the patched registry behaves exactly like the
    /// original: the most-utilized operator 2 absorbs the deallocation.
    function test_patched_normalDeallocationUnchanged() public {
        OperatorRegistry registry = new OperatorRegistry();
        registry.addOperator(1, 100, 5);
        registry.addOperator(2, 100, 15);
        registry.initializeHeap();

        assertEq(registry.deallocateETHDeposits(3), 3, "deallocation fully served");
        (,, uint40 op2Exited) = registry.validatorDetails(2);
        assertEq(op2Exited, 3, "most-utilized operator 2 absorbs it");
        (,, uint40 op1Exited) = registry.validatorDetails(1);
        assertEq(op1Exited, 0, "operator 1 untouched");
    }
}
