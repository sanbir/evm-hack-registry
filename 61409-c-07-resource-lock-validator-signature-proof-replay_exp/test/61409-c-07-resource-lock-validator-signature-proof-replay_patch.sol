// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): validate() reverts
// with ProofAlreadyConsumed when the same proof is presented again, the
// consumed-bidHash check Etherspot shipped in commit bbbbf946. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it
// runs.
import "../patch/src/test/61409-c-07-resource-lock-validator-signature-proof-replay.sol";

// Patch verification for finding 61409 (ResourceLock proof is never consumed).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61409-c-07-resource-lock-validator-signature-proof-replay_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61409PatchTest is Test {
    /// Same attack, patched validator: the first proof succeeds, the replay
    /// with a new nonce reverts, and the wallet executes only once.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ResourceLockValidator validator = exploit.validator();
        LockedWallet wallet = exploit.wallet();
        bytes32 proof = exploit.PROOF();

        vm.expectRevert(abi.encodeWithSelector(ResourceLockValidator.ProofAlreadyConsumed.selector, proof));
        exploit.run();

        // run() is one transaction, so the first execute is rolled back with it.
        assertFalse(exploit.replayed(), "replay flag stays false");
        assertEq(wallet.executions(), 0, "run() rolled back the first execute");
        assertEq(validator.validations(), 0, "run() rolled back the first validation");
        assertFalse(validator.consumed(proof), "run() rolled back the consumed flag");

        // After a successful first use, a second nonce cannot reuse the proof.
        assertTrue(validator.validate(proof, 0), "first validation still succeeds");
        wallet.execute(proof);
        assertEq(wallet.executions(), 1, "honest first execute");
        assertTrue(validator.consumed(proof), "proof marked consumed");

        vm.expectRevert(abi.encodeWithSelector(ResourceLockValidator.ProofAlreadyConsumed.selector, proof));
        validator.validate(proof, 1);

        assertEq(wallet.executions(), 1, "wallet did not execute the replay");
        assertEq(validator.validations(), 1, "replay revert rolled back the counter");
        assertTrue(validator.consumed(proof), "proof stays consumed");
    }

    /// Honest use still works: a fresh proof validates once, the wallet can
    /// execute, a zero proof is rejected, and a different proof still validates.
    function test_patched_firstProofAndWalletExecuteStillWork() public {
        ResourceLockValidator validator = new ResourceLockValidator();
        LockedWallet wallet = new LockedWallet();
        bytes32 proof = keccak256("honest-resource-lock");
        bytes32 other = keccak256("another-resource-lock");

        assertTrue(validator.validate(proof, 0), "fresh proof accepted");
        assertTrue(validator.consumed(proof), "fresh proof consumed");
        wallet.execute(proof);
        assertEq(wallet.executions(), 1, "wallet executed the authorized call");

        assertFalse(validator.validate(bytes32(0), 0), "zero proof still rejected");
        assertFalse(validator.consumed(bytes32(0)), "zero proof is not consumed");

        assertTrue(validator.validate(other, 1), "a different proof still validates");
        wallet.execute(other);
        assertEq(wallet.executions(), 2, "second distinct proof executes");
        assertEq(validator.validations(), 3, "three validate calls recorded");
    }
}
