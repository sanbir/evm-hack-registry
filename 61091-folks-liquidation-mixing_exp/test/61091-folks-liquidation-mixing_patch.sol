// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.liquidate() reverts
// with BorrowTypeMismatch() when the bucket that would receive the liquidated stable debt
// already carries an outstanding variable balance. This is the model of Folks Finance's fix
// (prepareLiquidation checks liquidatorLoanBorrow.balance > 0 instead of .amount > 0).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/61091-folks-liquidation-mixing.sol";

// Patch verification for finding 61091 (liquidation mixes stable and variable debt).
// The control (the debt is mixed on the original code) is the PoC's own test,
// test/61091-folks-liquidation-mixing_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61091PatchTest is Test {
    // Storage slots of Vulnerable: stableBorrow = slot 0, variableBorrow = slot 1.
    bytes32 internal constant STABLE_SLOT = bytes32(uint256(0));
    bytes32 internal constant VARIABLE_SLOT = bytes32(uint256(1));

    /// Same attack, patched victim: liquidate() refuses to push the 40 stable debt into a
    /// bucket that still owes 60 variable debt, so the two debt types are never mixed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.stableBorrow(), 40, "setup: stable debt");
        assertEq(bug.variableBorrow(), 60, "setup: variable debt");

        vm.expectRevert(Vulnerable.BorrowTypeMismatch.selector);
        e.attack();

        // Nothing moved: the stable and the variable debt stay in their own buckets.
        assertEq(bug.stableBorrow(), 40, "stable debt untouched");
        assertEq(bug.variableBorrow(), 60, "variable debt untouched");
        assertFalse(e.success(), "no mixed state recorded");
        console2.log("patched stableBorrow", bug.stableBorrow());
        console2.log("patched variableBorrow", bug.variableBorrow());
    }

    /// Liquidation still works when the receiving bucket has no outstanding balance (as a
    /// Folks liquidator with no borrow in the pool takes over the violator's borrow): the
    /// whole 40 of debt is transferred and nothing is lost or created.
    function test_patched_liquidationIntoEmptyBucketWorks() public {
        Vulnerable bug = new Vulnerable();
        vm.store(address(bug), VARIABLE_SLOT, bytes32(uint256(0)));
        assertEq(bug.variableBorrow(), 0, "empty receiving bucket");

        bug.liquidate();

        assertEq(bug.stableBorrow(), 0, "violator debt transferred");
        assertEq(bug.variableBorrow(), 40, "receiver holds exactly the transferred debt");
    }

    /// The check keys on the outstanding balance: any non-zero balance, however small,
    /// blocks the mix (the original bug let a zero principal with a non-zero balance through).
    function test_patched_smallOutstandingBalanceStillBlocks() public {
        Vulnerable bug = new Vulnerable();
        vm.store(address(bug), VARIABLE_SLOT, bytes32(uint256(1)));

        vm.expectRevert(Vulnerable.BorrowTypeMismatch.selector);
        bug.liquidate();

        assertEq(bug.stableBorrow(), 40, "stable debt untouched");
        assertEq(bug.variableBorrow(), 1, "variable balance untouched");
        assertEq(uint256(vm.load(address(bug), STABLE_SLOT)), 40, "slot 0 is stableBorrow");
    }
}
