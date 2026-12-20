// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setPrice rejects a
// non-positive price and scales the reported value by 10^expo, the adjustment
// Relative Finance shipped for PythDataStreamProvider. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/51982-pyth-price-exponent-mismatch.sol";

// Patch verification for finding 51982 (Pyth price and exponent mismatch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51982-pyth-price-exponent-mismatch_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51982PatchTest is Test {
    /// Same attack, patched victim: setPrice(-5, -2) reverts, so reported is never
    /// written as the wrapped unsigned value 2^64-5.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        vm.expectRevert(bytes("InvalidDataStreamPrices"));
        e.attack();

        assertEq(bug.storedPrice(), 0, "price not stored");
        assertEq(bug.storedExpo(), 0, "expo not stored");
        assertEq(bug.reported(), 0, "reported stays 0");
        assertFalse(e.success(), "attack flag stays false");
        console2.log("patched reported");
        console2.log(bug.reported());
        console2.log("patched storedPrice");
        console2.logInt(int256(bug.storedPrice()));
    }

    /// An honest feed still stores the signed fields, and a negative exponent
    /// divides the mantissa instead of being ignored.
    function test_patched_negativeExpoDividesReportedPrice() public {
        Vulnerable v = new Vulnerable();

        v.setPrice(500, -2);
        assertEq(v.storedPrice(), 500, "stored mantissa");
        assertEq(v.storedExpo(), -2, "stored expo");
        assertEq(v.reported(), 5, "500 * 10^-2");
        console2.log("honest reported 500,-2");
        console2.log(v.reported());

        v.setPrice(7, 0);
        assertEq(v.reported(), 7, "expo 0 keeps the mantissa");

        v.setPrice(3, 2);
        assertEq(v.reported(), 300, "positive expo multiplies");
        assertEq(v.storedPrice(), 3, "positive expo still stores the mantissa");
        assertEq(v.storedExpo(), 2, "positive expo stored");
    }
}
