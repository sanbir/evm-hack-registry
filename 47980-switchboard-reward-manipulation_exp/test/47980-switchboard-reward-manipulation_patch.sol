// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateEnclave() now records
// the ETH it is funded with in enclaveBalance, and addReward() refuses to let the
// reward exceed that balance, the reduced model's form of OtterSec's remediation
// ("prevent reward payouts if the reward amount is larger than the enclave balance").
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/47980-switchboard-reward-manipulation.sol";

// Patch verification for finding 47980 (Switchboard reward manipulation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/47980-switchboard-reward-manipulation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Reward47980PatchTest is Test {
    /// Same attack, patched contract: the enclave is updated with no funds, so raising
    /// the reward to 1000 exceeds the enclave balance (0) and reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.rewards(), 0, "setup: no reward");
        assertEq(bug.enclaveBalance(), 0, "setup: enclave unfunded");

        vm.expectRevert(bytes("reward exceeds enclave balance"));
        e.attack();

        assertEq(bug.rewards(), 0, "reward not raised above the funded balance");
        assertFalse(bug.enclaveUpdated(), "whole attack rolled back");
        assertFalse(e.success(), "attack recorded no success");
    }

    /// An enclave funded at updateEnclave() can still carry a reward up to its balance;
    /// only the excess is refused.
    function test_patched_fundedRewardStillWorks() public {
        Vulnerable bug = new Vulnerable();

        bug.updateEnclave{value: 1000}();
        assertTrue(bug.enclaveUpdated(), "enclave updated");
        assertEq(bug.enclaveBalance(), 1000, "enclave funded with 1000 wei");
        assertEq(address(bug).balance, 1000, "contract holds the funding");

        bug.addReward(600);
        bug.addReward(400);
        assertEq(bug.rewards(), 1000, "reward up to the enclave balance is accepted");

        vm.expectRevert(bytes("reward exceeds enclave balance"));
        bug.addReward(1);
        assertEq(bug.rewards(), 1000, "reward unchanged after the refused excess");
    }
}
