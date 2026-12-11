// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SessionClaimModule.claim
// requires the requested session to be the signer's own session key, the binding
// Etherspot added to CredibleAccountModule's call validation for Shieldify H-01.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/62848-h-01-sessionkey-owner-impersonate-session-key-owner.sol";

// Patch verification for finding 62848 (a session key can consume a sibling session).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62848-h-01-sessionkey-owner-impersonate-session-key-owner_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62848PatchTest is Test {
    address internal constant SESSION_ONE = address(0x1001);
    address internal constant SESSION_TWO = address(0x1002);
    address internal constant WALLET = address(0xBEEF);

    /// Same attack, patched module: SESSION_TWO's claim naming SESSION_ONE reverts,
    /// so SESSION_ONE is not consumed and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SessionClaimModule module = exploit.module();

        vm.expectRevert(bytes("session key not signer"));
        exploit.run();

        assertFalse(module.claimed(SESSION_ONE), "SESSION_ONE not consumed");
        assertFalse(module.claimed(SESSION_TWO), "SESSION_TWO not consumed");
        assertFalse(exploit.impersonated(), "no impersonation recorded");
        assertEq(module.sessionWallet(SESSION_ONE), address(0), "run rolled back");

        // The same cross-session claim on a module where both sessions are live.
        module.enable(SESSION_ONE, WALLET);
        module.enable(SESSION_TWO, WALLET);
        vm.expectRevert(bytes("session key not signer"));
        module.claim(SESSION_TWO, SESSION_ONE, WALLET);
        assertFalse(module.claimed(SESSION_ONE), "SESSION_ONE still unclaimed");
        console2.log("SESSION_ONE claimed after cross-session claim:", module.claimed(SESSION_ONE));
    }

    /// Each session key can still claim its own session, once, for its own wallet.
    function test_patched_ownSessionClaimStillWorks() public {
        SessionClaimModule module = new SessionClaimModule();
        module.enable(SESSION_ONE, WALLET);
        module.enable(SESSION_TWO, WALLET);

        module.claim(SESSION_ONE, SESSION_ONE, WALLET);
        assertTrue(module.claimed(SESSION_ONE), "SESSION_ONE claims itself");
        assertFalse(module.claimed(SESSION_TWO), "SESSION_TWO untouched");

        module.claim(SESSION_TWO, SESSION_TWO, WALLET);
        assertTrue(module.claimed(SESSION_TWO), "SESSION_TWO claims itself");

        // The existing checks still hold.
        vm.expectRevert(bytes("already claimed"));
        module.claim(SESSION_ONE, SESSION_ONE, WALLET);

        address otherSession = address(0x2001);
        module.enable(otherSession, address(0xCAFE));
        vm.expectRevert(bytes("signer not wallet session"));
        module.claim(otherSession, otherSession, WALLET);
    }
}
