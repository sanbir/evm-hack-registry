// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.register marks
// existence under the same key it stores the token under (`exists[id]`) instead of a
// different, fixed key (`exists[1]`), so the write path and the lookup path agree.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/48698-abacus-token-mapping.sol";

// Patch verification for finding 48698 (Abacus Vault: tokenMapping is written and read
// with inconsistent keys).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48698-abacus-token-mapping_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48698PatchTest is Test {
    /// Same attack, patched contract: registering id 7 marks id 7 as mapped, so the lookup
    /// agrees with the stored token and the exploit's "registered but not mapped" check fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertFalse(v.isMapped(7), "id 7 not mapped before the attack");

        e.attack();

        assertEq(v.tokenMapping(7), address(0xBEEF), "token stored under id 7");
        assertTrue(v.isMapped(7), "id 7 reported as mapped");
        assertFalse(v.exists(1), "no stray existence flag on key 1");
        assertFalse(e.success(), "lookup no longer disagrees with the mapping");
        console2.log("patched: isMapped(7) after register(7) =", v.isMapped(7));
        console2.log("patched: exists(1) after register(7) =", v.exists(1));
    }

    /// The patched register still serves honest users: every registered id (including 1)
    /// is reported as mapped under its own key, ids never registered stay unmapped, and
    /// re-registering an id updates its token without touching other ids.
    function test_patched_registerAndLookupAgree() public {
        Vulnerable v = new Vulnerable();

        v.register(1, address(0xA1));
        v.register(42, address(0xB2));

        assertTrue(v.isMapped(1), "id 1 mapped");
        assertTrue(v.isMapped(42), "id 42 mapped");
        assertFalse(v.isMapped(7), "unregistered id 7 stays unmapped");
        assertEq(v.tokenMapping(1), address(0xA1), "id 1 token");
        assertEq(v.tokenMapping(42), address(0xB2), "id 42 token");

        v.register(42, address(0xC3));
        assertEq(v.tokenMapping(42), address(0xC3), "id 42 token updated");
        assertTrue(v.isMapped(42), "id 42 still mapped");
        assertEq(v.tokenMapping(1), address(0xA1), "id 1 untouched");
    }
}
