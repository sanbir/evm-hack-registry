// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Diamond.failEnclave()
// reverts when queueReward is larger than the failed enclave's balance, and pays the
// reward out of that balance. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Diamond, Exploit} from "../patch/src/test/47980-reward-manipulation-ottersec-none-switchboard-evm-pdf.sol";

// Patch verification for finding 47980 (OtterSec, Switchboard EVM: reward manipulation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/47980-reward-manipulation-ottersec-none-switchboard-evm-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47980PatchTest is Test {
    address constant VERIFIER_OWNER = address(0xA11CE);
    address constant VERIFIER = address(0x1001);
    address constant ENCLAVE = address(0x2002);

    /// Same attack, patched Diamond: failEnclave refuses to pay a 10 ETH reward out of an
    /// enclave that posted 0, so run() reverts and the victim's ETH stays in the diamond.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Diamond diamond = e.diamond();
        vm.deal(address(diamond), 10 ether);
        uint256 before = address(e).balance;

        vm.expectRevert(bytes("reward exceeds enclave balance"));
        e.run();

        assertEq(address(e).balance, before, "attacker received nothing");
        assertEq(address(diamond).balance, 10 ether, "victim ETH stays in the diamond");
        assertEq(diamond.enclaveBalance(diamond.victimEnclave()), 10 ether, "victim enclave still credited");
        assertEq(diamond.queueReward(), 0, "reward raise rolled back with the revert");
    }

    /// Honest flow: an enclave that paid the 1 ETH reward in updateEnclave is failed by a
    /// verifier; the verifier's owner gets exactly that 1 ETH, taken from the failed
    /// enclave's balance. The victim's 10 ETH is untouched and the same reward cannot be
    /// paid a second time.
    function test_patched_fundedRewardIsPaidOnce() public {
        Diamond diamond = new Diamond();
        vm.deal(address(diamond), 10 ether);
        diamond.setAttestationQueueConfig(1 ether);

        diamond.updateEnclave{value: 1 ether}(ENCLAVE);
        assertEq(diamond.enclaveBalance(ENCLAVE), 1 ether, "enclave funded with the reward");
        diamond.forceOverrideVerify(VERIFIER);

        vm.prank(VERIFIER_OWNER);
        diamond.failEnclave(VERIFIER, ENCLAVE);

        assertEq(VERIFIER_OWNER.balance, 1 ether, "verifier owner paid the funded reward");
        assertTrue(diamond.failed(ENCLAVE), "enclave marked failed");
        assertEq(diamond.enclaveBalance(ENCLAVE), 0, "reward debited from the enclave");
        assertEq(address(diamond).balance, 10 ether, "victim ETH untouched");

        vm.prank(VERIFIER_OWNER);
        vm.expectRevert(bytes("reward exceeds enclave balance"));
        diamond.failEnclave(VERIFIER, ENCLAVE);
        assertEq(VERIFIER_OWNER.balance, 1 ether, "no second payout");
    }

    /// A zero-reward queue still works: updateEnclave is free and failEnclave pays nothing.
    function test_patched_zeroRewardQueueStillWorks() public {
        Diamond diamond = new Diamond();
        vm.deal(address(diamond), 10 ether);

        diamond.updateEnclave{value: 0}(ENCLAVE);
        diamond.forceOverrideVerify(VERIFIER);
        vm.prank(VERIFIER_OWNER);
        diamond.failEnclave(VERIFIER, ENCLAVE);

        assertTrue(diamond.failed(ENCLAVE), "enclave marked failed");
        assertEq(VERIFIER_OWNER.balance, 0, "nothing paid");
        assertEq(address(diamond).balance, 10 ether, "victim ETH untouched");
    }
}
