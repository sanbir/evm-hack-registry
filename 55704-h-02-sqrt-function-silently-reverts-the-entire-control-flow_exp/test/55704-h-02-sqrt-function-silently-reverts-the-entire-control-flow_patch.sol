// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the inlined
// Float128.sqrt zero path returns packed 0 and continues, the fix Forte
// shipped in float128 PR #36 / commit c81dcea. Exploit and the attack it
// runs are otherwise the same as the vulnerable file.
import "../patch/src/test/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow.sol";

// Patch verification for finding 55704 (Float128.sqrt stop() on packed 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow_exp.sol.
//
// Run offline: forge test --offline -vv
contract H02SqrtPatchTest is Test {
    uint256 constant NEGATIVE_PACKED =
        0x1000000000000000000000000000000000000000000000000000000000000;

    /// Same attack, patched oracle: computeAndSettle(0) returns a word and
    /// settles, so the PoC's empty-returndata assertion reverts. A direct
    /// zero call on the same oracle shows settlement now completes.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VulnerableOracle oracle = exploit.oracle();

        vm.expectRevert(bytes("stop() returns empty data, not packed 0"));
        exploit.run();

        // Constructor state survived the reverted run(); the harm path now settles.
        oracle.reset();
        (bool ok, bytes memory ret) =
            address(oracle).call(abi.encodeWithSelector(VulnerableOracle.computeAndSettle.selector, uint256(0)));
        assertTrue(ok, "sqrt(0) call succeeds");
        assertEq(ret.length, 32, "returns a packed word, not empty stop() data");
        assertEq(abi.decode(ret, (uint256)), 0, "sqrt(0) = 0");
        assertTrue(oracle.settled(), "settlement runs after sqrt(0)");
        assertEq(oracle.lastResult(), 0, "lastResult recorded");
    }

    /// Honest flows through the patched function still work: non-zero and zero
    /// both settle and return 0; a negative packed float still reverts.
    function test_patched_zeroAndNonZeroStillSettle() public {
        VulnerableOracle oracle = new VulnerableOracle();

        uint256 rNz = oracle.computeAndSettle(1);
        assertEq(rNz, 0, "non-zero path returns 0 in this reduction");
        assertTrue(oracle.settled(), "non-zero settles");

        oracle.reset();
        assertFalse(oracle.settled(), "reset clears settled");

        uint256 rZ = oracle.computeAndSettle(0);
        assertEq(rZ, 0, "sqrt(0) returns 0");
        assertTrue(oracle.settled(), "zero path settles");
        assertEq(oracle.lastResult(), 0, "zero path records lastResult");

        oracle.reset();
        vm.expectRevert(bytes("float128: squareroot of negative"));
        oracle.computeAndSettle(NEGATIVE_PACKED);
        assertFalse(oracle.settled(), "negative input does not settle");
    }
}
