// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.withdrawUser
// deducts the withdrawing user's whole remaining deposit from totalCdsDepositedAmount
// instead of a fraction of it, the intent of the finding's mitigation. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45460-autonomint-withdraw-accounting.sol";

// Patch verification for finding 45460 (Autonomint CDSLib::withdrawUser deducts the wrong
// amount from totalCdsDepositedAmount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45460-autonomint-withdraw-accounting_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45460PatchTest is Test {
    /// Same attack, patched contract: withdrawing a 10-unit deposit removes all 10 from
    /// the total (100 -> 90), so the total no longer overstates what is still deposited
    /// and the exploit's check for the buggy 99 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.totalCdsDepositedAmount(), 100, "starting total");

        e.attack();

        assertEq(v.totalCdsDepositedAmount(), 90, "full 10-unit deposit deducted");
        assertFalse(e.success(), "total is not left at the buggy 99");
        console2.log("patched: totalCdsDepositedAmount after withdrawing 10 =", v.totalCdsDepositedAmount());
    }

    /// The patched withdrawUser still serves honest users: successive withdrawals deduct
    /// exactly what each user had deposited, the total reaches 0 once every deposit is
    /// withdrawn, and withdrawing more than is recorded still reverts.
    function test_patched_withdrawalsKeepTotalInSync() public {
        Vulnerable v = new Vulnerable();

        v.withdrawUser(30);
        assertEq(v.totalCdsDepositedAmount(), 70, "first user's 30 deducted");
        v.withdrawUser(25);
        assertEq(v.totalCdsDepositedAmount(), 45, "second user's 25 deducted");
        v.withdrawUser(45);
        assertEq(v.totalCdsDepositedAmount(), 0, "total is 0 once all deposits are withdrawn");

        vm.expectRevert(stdError.arithmeticError);
        v.withdrawUser(1);
    }
}
