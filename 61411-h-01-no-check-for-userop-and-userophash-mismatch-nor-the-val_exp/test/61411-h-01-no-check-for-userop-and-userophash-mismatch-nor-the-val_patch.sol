// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): validateUserOp reverts
// with CredibleAccountModule_InvalidCaller unless msg.sender is userOp.sender, the
// check Etherspot shipped in commit bbbbf94. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61411-h-01-no-check-for-userop-and-userophash-mismatch-nor-the-val.sol";

// Patch verification for finding 61411 (validateUserOp does not bind the caller
// to userOp.sender). The control (the attack succeeds on the original code) is
// the PoC's own test, test/61411-h-01-no-check-for-userop-and-userophash-mismatch-nor-the-val_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61411PatchTest is Test {
    /// Same attack, patched module: the direct validateUserOp call reverts because
    /// the exploit is not userOp.sender, so run() rolls back and the session is
    /// never claimed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CredibleAccountModule module = e.module();
        ModularAccount scw = e.scw();
        address sessionKey = e.SESSION_KEY();

        vm.expectRevert(bytes("validateUserOp should succeed for attacker"));
        e.run();

        // run() rolls back, including the victim's enableSessionKey in the same call.
        assertFalse(module.isSessionClaimed(sessionKey), "session was not claimed");
        assertEq(module.lockedTokens(address(scw)), 0, "enable rolled back with the revert");
        assertFalse(e.sessionClaimedByAttacker(), "attacker did not record a claim");
        assertFalse(e.victimExecuteReverted(), "victim path was not bricked");
        assertEq(e.lockedAfterAttack(), 0, "attack recorded no stuck balance");
    }

    /// Honest users still validate from the account and still release locked tokens.
    function test_patched_accountCanValidateAndRelease() public {
        CredibleAccountModule module = new CredibleAccountModule();
        ModularAccount scw = new ModularAccount(module);
        address sessionKey = address(0x5E55);
        scw.installAndEnable(sessionKey, 1000);

        PackedUserOperation memory op;
        op.sender = address(scw);
        op.nonce = 0;
        op.callData = abi.encodeWithSignature("claimTo(address)", address(0x5017E8));
        bytes memory sig = new bytes(65);
        for (uint256 i = 0; i < 20; i++) {
            sig[i] = bytes20(sessionKey)[i];
        }
        op.signature = sig;
        bytes32 hash = keccak256(abi.encode(op.sender, op.nonce, op.callData));

        // Direct call from this test (not the account) must fail and leave the session live.
        vm.expectRevert(CredibleAccountModule.CredibleAccountModule_InvalidCaller.selector);
        module.validateUserOp(op, hash);
        assertFalse(module.isSessionClaimed(sessionKey), "direct call did not claim the session");
        assertEq(module.lockedTokens(address(scw)), 1000, "tokens still locked for the account");

        vm.prank(address(scw));
        uint256 validation = module.validateUserOp(op, hash);
        assertEq(validation, VALIDATION_SUCCESS, "account validateUserOp succeeded");
        assertTrue(module.isSessionClaimed(sessionKey), "account claimed the session");

        CredibleAccountModule module2 = new CredibleAccountModule();
        ModularAccount scw2 = new ModularAccount(module2);
        scw2.installAndEnable(sessionKey, 1000);
        op.sender = address(scw2);
        hash = keccak256(abi.encode(op.sender, op.nonce, op.callData));

        vm.expectRevert(CredibleAccountModule.CredibleAccountModule_InvalidCaller.selector);
        module2.validateUserOp(op, hash);
        assertFalse(module2.isSessionClaimed(sessionKey), "failed direct call left the session live");

        assertTrue(scw2.executeUserOp(sessionKey), "legit execute after a rejected direct call");
        assertTrue(module2.isSessionClaimed(sessionKey), "claimed");
        assertEq(module2.lockedTokens(address(scw2)), 0, "tokens released");
    }
}
