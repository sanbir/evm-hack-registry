// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff). The only change is the HyVM
// master runtime: the op_callcode handler (jump-table entry 0xf2 -> 0x11c9) now runs
// `0x00 0x00 revert`, the fix Nested Finance shipped in NestedFi/HyVM@5ede72f
// ("fix: revert for callcode opcode (#39)"). Every other byte of the 5376-byte audited
// runtime, the Exploit and the attack it runs are unchanged.
import "../patch/src/test/29663-unprotected-callcode-allows-anyone-to-destroy-the-hyvm-maste.sol";

// Patch verification for finding 29663 (TOB-NESTED: unprotected CALLCODE destroys the
// HyVM master). The control (the attack succeeds on the original bytecode) is the PoC's
// own test, test/29663-unprotected-callcode-allows-anyone-to-destroy-the-hyvm-maste_exp.sol.
//
// Run offline: forge test --offline -vv

/// @dev Target for the CALL-opcode functionality check: returns 7.
contract Seven {
    fallback(bytes calldata) external returns (bytes memory) {
        return abi.encode(uint256(7));
    }
}

contract HyVMCallcodePatchTest is Test {
    address payable internal constant ATTACKER = payable(0x1111111111111111111111111111111111111111);
    uint256 internal constant MASTER_CODE_SIZE = 5376;

    // PUSH1 0x2a PUSH1 0 MSTORE PUSH1 0x20 PUSH1 0 RETURN  -> returns uint256(42)
    bytes internal constant RETURN_42 = hex"602a60005260206000f3";

    /// Same attack as the Playground run (Exploit.run with 5 ETH), patched HyVM: the
    /// CALLCODE program makes the master revert, so `run()` reverts at its
    /// `require(ok, ...)` and nothing is destroyed or drained.
    function test_patched_exploitBlocked() public {
        vm.deal(ATTACKER, 10 ether);
        vm.prank(ATTACKER);
        Exploit exploit = new Exploit();
        address hyvm = exploit.hyvm();
        assertEq(hyvm.code.length, MASTER_CODE_SIZE, "setup: patched master deployed");

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("hyvm accepted the malicious callcode program"));
        exploit.run{value: 5 ether}();

        // No harm: the master keeps its code, no ETH moved, nothing was stolen.
        assertEq(hyvm.code.length, MASTER_CODE_SIZE, "master code intact");
        assertEq(hyvm.balance, 0, "master balance unchanged");
        assertEq(ATTACKER.balance, 10 ether, "attacker gained nothing");
        assertEq(exploit.masterBalanceStolen(), 0, "nothing recorded as stolen");
        assertEq(exploit.destroyer(), address(0), "attack rolled back entirely");

        // The interpreter still serves the next user.
        (bool ok, bytes memory ret) = hyvm.call(RETURN_42);
        assertTrue(ok, "master still executes programs");
        assertEq(abi.decode(ret, (uint256)), 42, "program result");
    }

    /// Honest programs still run on the patched master: a direct call, the wallet-style
    /// delegatecall into HyVM, and a CALL (the handler right before op_callcode).
    function test_patched_honestProgramsStillRun() public {
        address hyvm = new Exploit().hyvm();

        (bool ok, bytes memory ret) = hyvm.call(RETURN_42);
        assertTrue(ok, "direct call");
        assertEq(abi.decode(ret, (uint256)), 42, "direct call result");

        (ok, ret) = hyvm.delegatecall(RETURN_42);
        assertTrue(ok, "delegatecall (Nested wallet pattern)");
        assertEq(abi.decode(ret, (uint256)), 42, "delegatecall result");

        // CALL(gas, seven, 0, 0, 0, 0, 0x20) then RETURN(0, 0x20)
        Seven seven = new Seven();
        bytes memory callProgram = abi.encodePacked(
            hex"6020600060006000600073", // PUSH1 0x20 (retSize), PUSH1 0 x4, PUSH20
            address(seven),
            hex"5af160206000f3"            // GAS CALL PUSH1 0x20 PUSH1 0 RETURN
        );
        (ok, ret) = hyvm.call(callProgram);
        assertTrue(ok, "CALL program");
        assertEq(abi.decode(ret, (uint256)), 7, "CALL return data copied back");
    }
}

/// The registry test's model: the master holds 5 ETH and the attacker submits the
/// CALLCODE program directly. The attack runs in setUp so that, had a SELFDESTRUCT
/// executed, it would be finalized before the test body checks the master's code.
contract HyVMCallcodePatchDirectTest is Test {
    address internal attacker = address(0xA11CE);
    address internal hyvm;
    bool internal attackOk;

    function setUp() public {
        hyvm = new Exploit().hyvm();
        vm.deal(hyvm, 5 ether);

        Destroyer d = new Destroyer(payable(attacker));
        bytes memory program = abi.encodePacked(hex"6000600060006000600073", address(d), hex"5af200");

        vm.prank(attacker);
        (attackOk, ) = hyvm.call(program);
    }

    function test_patched_directCallcodeProgramCannotDestroyMaster() public {
        assertFalse(attackOk, "CALLCODE program now reverts");
        assertEq(hyvm.code.length, 5376, "master code intact after the transaction");
        assertEq(hyvm.balance, 5 ether, "master keeps its 5 ETH");
        assertEq(attacker.balance, 0, "attacker received nothing");

        (bool ok, bytes memory ret) = hyvm.call(hex"602a60005260206000f3");
        assertTrue(ok, "later user program runs");
        assertEq(abi.decode(ret, (uint256)), 42, "and actually executes");
    }
}
