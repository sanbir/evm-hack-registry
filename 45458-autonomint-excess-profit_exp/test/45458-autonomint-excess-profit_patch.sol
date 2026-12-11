// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.withdrawProfit()
// records that the caller has used the excess-profit value and refuses a second use,
// so one authorization pays out once per owner. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45458-autonomint-excess-profit.sol";

// Patch verification for AuditVault finding 45458 (Autonomint H-5, excess profit value replay).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45458-autonomint-excess-profit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Poc45458PatchTest is Test {
    /// Same attack, patched victim: the second withdrawProfit() with the same value reverts,
    /// which rolls back the whole attack, so nothing is paid out twice.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.withdrawn(), 0, "setup: nothing withdrawn");

        vm.expectRevert(bytes("excess profit already used"));
        e.attack();

        // The attack is rolled back: no payout recorded, the value is unused, no success flag.
        assertEq(bug.withdrawn(), 0, "no profit paid out");
        assertFalse(bug.excessProfitUsed(address(e)), "value not consumed by the reverted attack");
        assertFalse(e.success(), "attack did not reach 200");
    }

    /// The single honest withdrawal still works, and the same value cannot be reused.
    function test_patched_singleWithdrawPerOwnerStillWorks() public {
        Vulnerable bug = new Vulnerable();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        vm.prank(alice);
        bug.withdrawProfit();
        assertEq(bug.withdrawn(), 100, "alice paid once");
        assertTrue(bug.excessProfitUsed(alice), "alice's value consumed");

        // Another owner is unaffected by alice's withdrawal.
        vm.prank(bob);
        bug.withdrawProfit();
        assertEq(bug.withdrawn(), 200, "bob paid once");

        // Replaying alice's value is refused and pays nothing.
        vm.prank(alice);
        vm.expectRevert(bytes("excess profit already used"));
        bug.withdrawProfit();
        assertEq(bug.withdrawn(), 200, "no second payout");
    }
}
