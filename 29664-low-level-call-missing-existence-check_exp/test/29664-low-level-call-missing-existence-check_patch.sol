// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): functionDelegateCallUnverified
// now verifies the result the way Nested's functionDelegateCall does: a successful
// delegatecall that returns no data only counts if the target has code. Everything else
// is byte-for-byte the vulnerable file, including run(), the call that is attacked.
import "../patch/src/test/29664-low-level-call-missing-existence-check.sol";

/// Implementation with the Exploit's storage layout (three packed bools in slot 0), used
/// as a real delegatecall target: it runs in the caller's storage.
contract HonestImplementation {
    bool public callbackReportedSuccess;
    bool public stateChangeObserved;
    bool public confirmed;

    /// Writes the caller's state and returns a value.
    function markStateChange() external returns (uint256) {
        stateChangeObserved = true;
        return 42;
    }

    /// Writes the caller's state and returns nothing: empty returndata from a real contract.
    function markConfirmed() external {
        confirmed = true;
    }

    function fail() external pure {
        revert("implementation reverted");
    }
}

// Patch verification for finding 29664 (lack of contract existence check on the
// delegatecall in CallHelper.functionDelegateCallUnverified).
// The control (the empty-account delegatecall is accepted as success on the original
// code) is the PoC's own test, test/29664-low-level-call-missing-existence-check_exp.sol.
//
// Run offline: forge test --offline -vv
contract MissingCodeCheckPatchTest is Test {
    address internal constant EMPTY = address(0xBEEF);

    /// Same run, patched helper: the delegatecall to the codeless 0xBEEF is no longer
    /// accepted as success, so the false "payload ran" record is never written.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        assertEq(EMPTY.code.length, 0, "setup: target has no code");

        vm.expectRevert(bytes("Address: call to non-contract"));
        exploit.run();

        // Nothing was recorded: no reported success, no confirmation of the broken invariant.
        assertFalse(exploit.callbackReportedSuccess(), "no false success recorded");
        assertFalse(exploit.confirmed(), "invariant not confirmed");

        // The helper itself rejects the empty account directly too.
        vm.expectRevert(bytes("Address: call to non-contract"));
        exploit.functionDelegateCallUnverified(EMPTY, "");
    }

    /// The patched helper still runs real implementations: state is written in the
    /// caller's storage, return data comes back, an implementation that returns nothing
    /// is accepted because it has code, and a reverting call still fails.
    function test_patched_delegatecallToRealCodeStillWorks() public {
        Exploit exploit = new Exploit();
        HonestImplementation impl = new HonestImplementation();

        bytes memory ret =
            exploit.functionDelegateCallUnverified(address(impl), abi.encodeCall(HonestImplementation.markStateChange, ()));
        assertEq(abi.decode(ret, (uint256)), 42, "return data passed through");
        assertTrue(exploit.stateChangeObserved(), "state written in the caller's storage");

        ret = exploit.functionDelegateCallUnverified(address(impl), abi.encodeCall(HonestImplementation.markConfirmed, ()));
        assertEq(ret.length, 0, "empty return data");
        assertTrue(exploit.confirmed(), "code ran although nothing was returned");

        vm.expectRevert(bytes("delegatecall failed"));
        exploit.functionDelegateCallUnverified(address(impl), abi.encodeCall(HonestImplementation.fail, ()));
    }
}
