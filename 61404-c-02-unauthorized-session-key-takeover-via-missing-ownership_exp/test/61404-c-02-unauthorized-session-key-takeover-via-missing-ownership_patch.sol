// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): enableSessionKey
// reverts with SessionKeyAlreadyExists when sessionKeyToWallet[sessionKey] is
// already set, the uniqueness check Etherspot shipped in commit bbbbf946.
// Everything else is byte-for-byte the vulnerable file, including Exploit.
import "../patch/src/test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership.sol";

// Patch verification for finding 61404 (unauthorized session-key takeover in
// CredibleAccountModule.enableSessionKey). The control (the attack succeeds on
// the original code) is the PoC's own test,
// test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61404PatchTest is Test {
    /// Same attack, patched module: the attacker's enable reverts, so claim
    /// never pays. run() is one transaction, so the mint inside it is rolled
    /// back; the follow-up calls then show the victim keeping the 1000 escrow.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address sessionKey = e.sessionKey();

        vm.expectRevert(abi.encodeWithSelector(CredibleAccountModule.SessionKeyAlreadyExists.selector, sessionKey));
        e.run();

        assertEq(e.claimed(), 0, "run() recorded no claim");
        assertEq(e.token().balanceOf(address(this)), 0, "caller received nothing");
        assertEq(e.token().balanceOf(address(e)), 0, "run() rolled back the mint");

        Token token = e.token();
        CredibleAccountModule module = e.module();
        Victim victim = e.victim();
        uint256 n = e.N();

        token.mint(address(victim), n);
        victim.openSession(ISessionModule(address(module)), token, sessionKey, n);
        assertEq(module.sessionKeyToWallet(sessionKey), address(victim), "victim still owner");
        assertEq(token.balanceOf(address(module)), n, "escrow funded");

        vm.prank(address(e));
        vm.expectRevert(abi.encodeWithSelector(CredibleAccountModule.SessionKeyAlreadyExists.selector, sessionKey));
        module.enableSessionKey(sessionKey, 1, 1_900_000_000, address(token), 0);

        vm.prank(address(e));
        vm.expectRevert(CredibleAccountModule.NotOwner.selector);
        module.claim(sessionKey, address(token));

        assertEq(module.sessionKeyToWallet(sessionKey), address(victim), "takeover failed");
        assertEq(token.balanceOf(address(module)), n, "escrow stays");
        assertEq(token.balanceOf(address(e)), 0, "attacker holds 0");
        assertEq(token.balanceOf(address(this)), 0, "caller still holds 0");

        vm.prank(address(victim));
        uint256 paid = module.claim(sessionKey, address(token));
        assertEq(paid, n, "victim can still claim");
        assertEq(token.balanceOf(address(victim)), n, "victim recovered the escrow");
        assertEq(token.balanceOf(address(module)), 0, "module paid the owner");
    }

    /// Honest use still works: a first enable escrows 1000, the owner claims
    /// it, and a different session key can still be enabled.
    function test_patched_ownerCanStillEnableAndClaim() public {
        Token token = new Token();
        CredibleAccountModule module = new CredibleAccountModule();
        Victim victim = new Victim();
        address sessionKey = address(0x4444444444444444444444444444444444444444);
        address otherKey = address(0x5555555555555555555555555555555555555555);
        uint256 n = 1_000 ether;

        token.mint(address(victim), n);
        victim.openSession(ISessionModule(address(module)), token, sessionKey, n);
        assertEq(module.sessionKeyToWallet(sessionKey), address(victim), "key mapped");
        assertEq(token.balanceOf(address(module)), n, "escrow funded");

        vm.prank(address(victim));
        uint256 paid = module.claim(sessionKey, address(token));
        assertEq(paid, n, "owner claim pays");
        assertEq(token.balanceOf(address(victim)), n, "owner received the escrow");

        token.mint(address(victim), n);
        victim.openSession(ISessionModule(address(module)), token, otherKey, n);
        assertEq(module.sessionKeyToWallet(otherKey), address(victim), "a fresh key still enables");
        assertEq(token.balanceOf(address(module)), n, "second escrow funded");
    }
}
