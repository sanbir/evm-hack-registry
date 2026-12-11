// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CheckpointQuorum.submitCheckpoint
// requires the signatories to be strictly ascending before any weight is summed, the fix IPC
// shipped in validateActiveQuorumSignatures (consensus-shipyard/ipc PR #1338). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp.sol";

// Patch verification for finding 65088 (Recall H-01, duplicate signatories in submitCheckpoint).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65088PatchTest is Test {
    address internal constant MAL = address(0xA11CE);

    /// Same attack, patched quorum: the weight-6 validator listed 9 times is rejected as a
    /// duplicate before any weight is summed, so no checkpoint is accepted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CheckpointQuorum q = e.quorum();
        vm.deal(address(e), 100 ether);
        assertEq(q.totalActivePower(), 100, "setup: total power 100");
        assertEq(q.power(MAL), 6, "setup: attacker weight 6");

        vm.expectRevert(bytes("DuplicateValidatorSignaturesFound"));
        e.run();

        // No checkpoint was accepted and no forged weight was recorded.
        assertFalse(q.lastCheckpointAccepted(), "no checkpoint accepted");
        assertEq(q.acceptedWeight(), 0, "no weight accepted");
        assertEq(q.uniqueSignersOnLast(), 0, "no signer recorded");
        assertEq(q.power(MAL), 6, "attacker weight unchanged");
    }

    /// Honest flow: a real majority of distinct validators, listed in ascending address order,
    /// still gets its checkpoint accepted with the true summed weight.
    function test_patched_honestMajorityAccepted() public {
        Exploit e = new Exploit();
        CheckpointQuorum q = e.quorum();

        // 0xB001..0xB005: weights 11+11+11+11+10 = 54 >= threshold 51.
        address[] memory signatories = new address[](5);
        bytes[] memory signatures = new bytes[](5);
        for (uint256 i; i < 5; i++) {
            signatories[i] = address(uint160(0xB001 + i));
            signatures[i] = hex"00";
        }
        q.submitCheckpoint(signatories, signatures);

        assertTrue(q.lastCheckpointAccepted(), "accepted");
        assertEq(q.acceptedWeight(), 54, "true weight of 5 distinct validators");
        assertEq(q.uniqueSignersOnLast(), 5, "5 unique signers");
        console2.log("honest accepted weight", q.acceptedWeight());
    }

    /// The other checks still hold: unsorted lists are rejected, a lone validator is rejected
    /// as below threshold, and a sorted minority without the majority is rejected.
    function test_patched_rejectsUnsortedAndMinority() public {
        Exploit e = new Exploit();
        CheckpointQuorum q = e.quorum();
        bytes[] memory sig2 = new bytes[](2);

        address[] memory unsorted = new address[](2);
        unsorted[0] = address(0xB002);
        unsorted[1] = address(0xB001);
        vm.expectRevert(bytes("SignatureAddressesNotSorted"));
        q.submitCheckpoint(unsorted, sig2);

        address[] memory lone = new address[](1);
        lone[0] = MAL;
        vm.expectRevert(bytes("WeightsSumLessThanThreshold"));
        q.submitCheckpoint(lone, new bytes[](1));

        // 0xB001..0xB004 (44) + 0xA11CE (6) = 50 < 51, ascending order.
        address[] memory minority = new address[](5);
        for (uint256 i; i < 4; i++) {
            minority[i] = address(uint160(0xB001 + i));
        }
        minority[4] = MAL;
        vm.expectRevert(bytes("WeightsSumLessThanThreshold"));
        q.submitCheckpoint(minority, new bytes[](5));

        assertFalse(q.lastCheckpointAccepted(), "nothing accepted");
    }
}
