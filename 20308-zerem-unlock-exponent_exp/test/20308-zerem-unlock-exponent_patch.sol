// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.unlock subtracts
// locked / 1, the linear case the report says to hardcode, and no longer divides by
// unlockExponent. Everything else is the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/20308-zerem-unlock-exponent.sol";

// Patch verification for finding 20308 (Zerem unlockExponent is wrong for every value
// other than 1). The control (unlock with exponent 2 leaves locked at 50) is the PoC's
// own test, test/20308-zerem-unlock-exponent_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20308PatchTest is Test {
    /// Same attack, patched contract: unlock releases the full 100, so the check for
    /// a remainder of 50 fails and success stays false.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.locked(), 100, "starting locked");
        assertEq(v.unlockExponent(), 2, "stored exponent is still 2");

        e.attack();

        assertEq(v.locked(), 0, "linear unlock releases the full balance");
        assertEq(v.unlockExponent(), 2, "exponent storage is untouched");
        assertFalse(e.success(), "locked is not left at 50");
        console2.log("patched locked after attack");
        console2.log(v.locked());
        console2.log("patched success (1 = true)");
        console2.log(e.success() ? 1 : 0);
    }

    /// An honest unlock releases the whole balance in one call, which is what exponent
    /// 1 does in this one-step model, and a second call on an empty balance stays at 0.
    function test_patched_linearUnlockReleasesAll() public {
        Vulnerable v = new Vulnerable();
        assertEq(v.locked(), 100, "starting locked");
        assertEq(v.unlockExponent(), 2, "exponent still stored");

        v.unlock();
        assertEq(v.locked(), 0, "one unlock releases 100");
        assertEq(v.unlockExponent(), 2, "exponent unchanged by unlock");

        v.unlock();
        assertEq(v.locked(), 0, "second unlock on 0 stays 0");
        console2.log("honest unlock leaves locked");
        console2.log(v.locked());
    }
}
