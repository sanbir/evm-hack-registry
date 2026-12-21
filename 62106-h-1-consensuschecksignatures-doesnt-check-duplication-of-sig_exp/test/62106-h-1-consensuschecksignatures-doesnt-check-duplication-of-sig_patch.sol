// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): checkSignatures
// rejects duplicate or out-of-order signers, the fix Mellow shipped in
// flexible-vaults PR 5. Everything else is the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.sol";

// Patch verification for finding 62106 (Consensus.checkSignatures accepts duplicated signers).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig_exp.sol.
//
// Run offline: forge test --offline -vv
contract ConsensusDedupPatchTest is Test {
    /// Same attack, patched check: the duplicated 0xBEEF signer is rejected, so
    /// run()'s "dedup check" assertion reverts and accepted stays false.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("dedup check"));
        e.run();

        assertFalse(e.accepted(), "duplicate signatures were not accepted");
        assertEq(e.uniqueSigners(), 0, "run() rolled back uniqueSigners");
    }

    /// Honest signature sets still pass: two distinct signers in ascending order
    /// meet the threshold of 2. Duplicates, reverse order, and a short list fail.
    function test_patched_uniqueOrderedSignersStillAccepted() public {
        Exploit e = new Exploit();
        address[] memory signatures = new address[](2);
        signatures[0] = address(0xBEEF);
        signatures[1] = address(0xCAFE);

        assertTrue(e.checkSignatures(signatures, 2), "two distinct ordered signers meet threshold 2");

        signatures[1] = address(0xBEEF);
        assertFalse(e.checkSignatures(signatures, 2), "duplicated signer is rejected");

        signatures[0] = address(0xCAFE);
        signatures[1] = address(0xBEEF);
        assertFalse(e.checkSignatures(signatures, 2), "out-of-order signers are rejected");

        address[] memory one = new address[](1);
        one[0] = address(0xBEEF);
        assertFalse(e.checkSignatures(one, 2), "below-threshold length is rejected");
    }
}
