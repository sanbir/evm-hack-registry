// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Sessions._removeAll
// walks the set from the tail, the fix Rhinestone shipped in PR 65. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/42065-arrays-are-not-properly-cleared-due-to-iteration-during-remo.sol";

// Patch verification for finding 42065 (arrays not cleared while iterating).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42065-arrays-are-not-properly-cleared-due-to-iteration-during-remo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42065PatchTest is Test {
    address constant SIGNER_A = address(uint160(0xA1));
    address constant SIGNER_B = address(uint160(0xB2));

    /// Same attack, patched Sessions: reverse removal empties the set, so the
    /// session key's pull reverts and the 900 USD never leaves the account.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("revoked"));
        e.run();

        // run() reverts as a whole, so the mint inside it is rolled back too.
        assertEq(e.usd().balanceOf(address(e.sessionKey())), 0, "key received nothing");
        assertEq(e.usd().balanceOf(address(e.account())), 0, "mint rolled back with the revert");
        assertEq(e.sessions().lengthOf(address(e.account())), 0, "no signer survived");
        assertFalse(e.sessions().contains(address(e.account()), address(e.sessionKey())));
    }

    /// Honest owner flow: three signers can still be installed and revoked, the
    /// set is empty afterwards, and a later pull cannot move the account's USD.
    function test_patched_revokeClearsEverySigner() public {
        Usd usd = new Usd();
        Sessions sessions = new Sessions();
        SessionKey key = new SessionKey();
        SmartAccount account = new SmartAccount(ISignerSet(address(sessions)), usd);
        key.bind(account);
        usd.mint(address(account), 900 ether);
        account.addSigner(SIGNER_A);
        account.addSigner(SIGNER_B);
        account.addSigner(address(key));

        assertEq(sessions.lengthOf(address(account)), 3, "three signers installed");
        assertTrue(sessions.contains(address(account), SIGNER_A));
        assertTrue(sessions.contains(address(account), SIGNER_B));
        assertTrue(sessions.contains(address(account), address(key)));

        account.revokeAllSigners();

        assertEq(sessions.lengthOf(address(account)), 0, "set cleared");
        assertFalse(sessions.contains(address(account), SIGNER_A));
        assertFalse(sessions.contains(address(account), SIGNER_B));
        assertFalse(sessions.contains(address(account), address(key)));
        assertEq(usd.balanceOf(address(account)), 900 ether, "900 still in the account");

        vm.expectRevert(bytes("revoked"));
        key.pull();
        assertEq(usd.balanceOf(address(key)), 0, "key received nothing");
        assertEq(usd.balanceOf(address(account)), 900 ether, "900 stayed");
    }
}
