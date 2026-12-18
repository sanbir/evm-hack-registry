// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.withdraw now computes
// the underlying `r` the burned shares are worth and debits it from `assets`, the finding's
// recommendation (`user.amount = user.amount - r`). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/19123-yield-ninja-withdraw-accounting.sol";

// Patch verification for finding 19123 (Yield Ninja NYProfitTakingVaultBaseV1.withdraw
// subtracts the burned shares from the user's recorded underlying deposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/19123-yield-ninja-withdraw-accounting_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19123PatchTest is Test {
    /// Same attack, patched contract: burning 10 shares now also debits the 10 units of
    /// underlying they are worth (assets 100 -> 90), so the record no longer keeps counting
    /// underlying that has left, and the exploit's check for the stale 100 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.shares(), 100, "starting shares");
        assertEq(v.assets(), 100, "starting assets");

        e.attack();

        assertEq(v.shares(), 90, "10 shares burned");
        assertEq(v.assets(), 90, "the 10 underlying they are worth is debited");
        assertFalse(e.success(), "assets are not left at the stale 100");
        console2.log("patched: shares after withdraw(10) =", v.shares());
        console2.log("patched: assets after withdraw(10) =", v.assets());
    }

    /// The patched withdraw still serves honest users: each withdrawal debits exactly the
    /// underlying its shares are worth, shares and assets stay in step down to zero, and
    /// withdrawing more shares than exist still reverts.
    function test_patched_withdrawalsKeepAccountingInSync() public {
        Vulnerable v = new Vulnerable();

        v.withdraw(30);
        assertEq(v.shares(), 70, "30 shares burned");
        assertEq(v.assets(), 70, "30 underlying debited");

        vm.expectRevert(stdError.arithmeticError);
        v.withdraw(71);

        v.withdraw(25);
        assertEq(v.shares(), 45, "25 more shares burned");
        assertEq(v.assets(), 45, "25 more underlying debited");
        v.withdraw(45);
        assertEq(v.shares(), 0, "all shares burned");
        assertEq(v.assets(), 0, "all underlying debited once every share is withdrawn");
    }
}
