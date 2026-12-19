// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SmartSession.check
// intersects each policy's ValidationData into the accumulator, the fix Rhinestone
// shipped in smartsessions PR 60. Everything else is byte-for-byte the vulnerable
// file, including SmartSessionFixed, Exploit, and the attack it runs.
import "../patch/src/test/42061-validationdata-not-always-intersected-properly-cantina-none.sol";

// Patch verification for finding 42061 (ValidationData overwritten instead of intersected).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42061-validationdata-not-always-intersected-properly-cantina-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42061PatchTest is Test {
    /// Same attack, patched SmartSession: the userOp validAfter survives the open
    /// action policy, so execute reverts and the 1,000 USDC stays in the session.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.session())), 1_000_000_000, "setup: session holds 1000 USDC");

        vm.expectRevert(bytes("outside window"));
        e.run();

        assertEq(e.token().balanceOf(address(e)), 0, "recipient got nothing");
        assertEq(e.token().balanceOf(address(e.session())), 1_000_000_000, "1000 USDC stayed");
    }

    /// check() still combines windows: two open policies stay open, and a later
    /// restrictive validUntil is kept even when the first policy is open.
    function test_patched_openPoliciesStillPassCheck() public {
        Usdc token = new Usdc();
        SmartSession session = new SmartSession(token);

        uint256[] memory open = new uint256[](2);
        open[0] = 0;
        open[1] = 0;
        uint256 openVd = session.check(open);
        assertFalse(session.blocked(openVd), "open policies stay unblocked");
        assertEq(uint48(openVd >> 208), 0, "open validAfter stays 0");

        uint256[] memory mixed = new uint256[](2);
        mixed[0] = 0;
        mixed[1] = uint256(uint48(100)) << 160; // validUntil = 100, validAfter = 0
        uint256 mixedVd = session.check(mixed);
        assertEq(uint48(mixedVd >> 160), 100, "later validUntil is kept");
        assertEq(uint48(mixedVd >> 208), 0, "open validAfter stays 0");

        uint256[] memory future = new uint256[](2);
        future[0] = uint256(type(uint48).max) << 208;
        future[1] = 0;
        uint256 futureVd = session.check(future);
        assertEq(uint48(futureVd >> 208), type(uint48).max, "userOp validAfter survives");
        assertTrue(session.blocked(futureVd), "future validAfter still blocks");
    }
}
