// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): enableSessionKey
// reverts with SessionKeyAlreadyExists when sessionKeyToWallet[sessionKey] is
// already set, the uniqueness check Etherspot shipped in commit bbbbf946.
// Everything else is byte-for-byte the vulnerable file, including Exploit.
import "../patch/src/test/61403-c-01-missing-session-key-uniqueness-validation-in-resourcelo.sol";

// Patch verification for finding 61403 (missing session-key uniqueness in
// CredibleAccountModule.enableSessionKey). The control (the attack succeeds on
// the original code) is the PoC's own test,
// test/61403-c-01-missing-session-key-uniqueness-validation-in-resourcelo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61403PatchTest is Test {
    /// Same attack, patched module: the second enable reverts, so the 1000 spend
    /// never happens. run() is one transaction, so the mint inside it is rolled
    /// back; the follow-up calls then show the wallet keeping 1000 after a
    /// first enable that locked only 100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address sessionKey = e.sessionKey();

        vm.expectRevert(abi.encodeWithSelector(CredibleAccountModule.SessionKeyAlreadyExists.selector, sessionKey));
        e.run();

        assertEq(e.spent(), 0, "run() recorded no spend");
        assertEq(e.token().balanceOf(address(this)), 0, "caller received nothing");
        assertEq(e.token().balanceOf(address(e)), 0, "run() rolled back the mint");

        Token token = e.token();
        CredibleAccountModule module = e.module();
        uint256 n = e.N();
        token.mint(address(e), n);
        uint48 firstUntil = e.FIRST_UNTIL();
        uint48 secondUntil = e.SECOND_UNTIL();
        uint256 firstLock = e.FIRST_LOCK();
        vm.startPrank(address(e));
        token.approve(address(module), n);
        module.enableSessionKey(sessionKey, 1, firstUntil, address(token), firstLock);
        vm.expectRevert(abi.encodeWithSelector(CredibleAccountModule.SessionKeyAlreadyExists.selector, sessionKey));
        module.enableSessionKey(sessionKey, 1, secondUntil, address(token), n);
        vm.stopPrank();

        vm.expectRevert(CredibleAccountModule.NoMatchingLock.selector);
        module.spend(sessionKey, address(e), address(token), address(this), n);

        assertEq(token.balanceOf(address(e)), n, "wallet kept its 1000");
        assertEq(token.balanceOf(address(this)), 0, "caller still holds 0");
        assertEq(module.validUntilOf(sessionKey, address(e)), e.FIRST_UNTIL(), "first window remains");
        assertEq(module.sessionKeyToWallet(sessionKey), address(e), "key still mapped to the wallet");
    }

    /// Honest use still works: a first enable locks 100, spend of that lock
    /// pays the caller, and a different session key can still be enabled.
    function test_patched_firstEnableAndSpendStillWork() public {
        Token token = new Token();
        CredibleAccountModule module = new CredibleAccountModule();
        address sessionKey = address(0x3333333333333333333333333333333333333333);
        address otherKey = address(0x4444444444444444444444444444444444444444);
        uint256 n = 1_000 ether;
        uint256 firstLock = 100 ether;

        token.mint(address(this), n);
        token.approve(address(module), n);
        module.enableSessionKey(sessionKey, 1, 1_800_000_000, address(token), firstLock);

        assertEq(module.validUntilOf(sessionKey, address(this)), 1_800_000_000, "first window stored");
        assertEq(module.sessionKeyToWallet(sessionKey), address(this), "key mapped");

        module.spend(sessionKey, address(this), address(token), address(this), firstLock);
        assertEq(token.balanceOf(address(this)), n, "spend returned the 100 lock to the wallet");

        module.enableSessionKey(otherKey, 1, 1_800_000_000, address(token), firstLock);
        assertEq(module.sessionKeyToWallet(otherKey), address(this), "a fresh key still enables");
        assertEq(module.validUntilOf(otherKey, address(this)), 1_800_000_000, "fresh key window stored");
    }
}
