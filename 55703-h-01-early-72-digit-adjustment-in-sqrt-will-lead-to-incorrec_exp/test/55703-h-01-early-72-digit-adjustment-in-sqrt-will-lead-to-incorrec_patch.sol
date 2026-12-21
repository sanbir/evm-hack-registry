// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): sqrtLargePath halves
// rExp before the 73-digit trim, the fix Forte shipped in float128 commit 26dbc57.
// Everything else is byte-for-byte the vulnerable file, including sqrtLargePathFixed
// and the Exploit run.
import "../patch/src/test/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec.sol";

// Patch verification for finding 55703 (early 72-digit adjustment in sqrt).
// The control (the off-by-one exponent on the original code) is the PoC's own
// test, test/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55703PatchTest is Test {
    uint256 internal constant POC_AMAN =
        3820000000000000000000000000000000000000000000000000000000000000000000000;
    int256 internal constant POC_AEXP = 2266;
    uint256 internal constant EXPECTED_MAN =
        195448202856920636357880189105054200888773427974465741390571759690634834;
    uint256 internal constant MAX_L_DIGIT_NUMBER =
        999999999999999999999999999999999999999999999999999999999999999999999999;

    /// Same run, patched sqrt: the large path returns exponent 1098, so the exploit's
    /// check of the old 1097 value reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VulnerableSqrt v = e.v();

        vm.expectRevert(bytes("buggy exponent"));
        e.run();

        (uint256 man, int256 off, bool L) = v.sqrtLargePath(POC_AMAN, POC_AEXP);
        assertTrue(L, "stays L-size");
        assertEq(man, EXPECTED_MAN, "72-digit mantissa");
        assertEq(int256(off) - 8192, 1098, "patched exponent");
        console2.log("patched exponent");
        console2.log(int256(off) - 8192);
        console2.log("patched mantissa");
        console2.log(man);
    }

    /// Honest large-path sqrt still returns the 72-digit mantissa and the halved
    /// exponent, including the 73-digit trim case and a no-trim neighbour.
    function test_patched_sqrtLargePathStillWorks() public {
        VulnerableSqrt v = new VulnerableSqrt();

        (uint256 man, int256 off, bool L) = v.sqrtLargePath(POC_AMAN, POC_AEXP);
        (uint256 manFixed, int256 offFixed, bool LFixed) = v.sqrtLargePathFixed(POC_AMAN, POC_AEXP);
        assertEq(man, manFixed, "mantissa matches control");
        assertEq(off, offFixed, "exponent matches control");
        assertEq(L, LFixed, "L flag matches control");
        assertTrue(L, "PoC input stays L-size");
        assertEq(man, EXPECTED_MAN, "PoC mantissa");
        assertEq(int256(off) - 8192, 1098, "PoC exponent 1098");
        assertLe(man, MAX_L_DIGIT_NUMBER, "mantissa fits 72 digits");

        // Same exponent, smaller mantissa: still a well-formed L-size result.
        uint256 aManSmall = 1000000000000000000000000000000000000000000000000000000000000000000000000;
        (uint256 man2, int256 off2, bool L2) = v.sqrtLargePath(aManSmall, POC_AEXP);
        (uint256 man2Fixed, int256 off2Fixed, bool L2Fixed) = v.sqrtLargePathFixed(aManSmall, POC_AEXP);
        assertEq(man2, man2Fixed, "small mantissa matches control");
        assertEq(off2, off2Fixed, "small exponent matches control");
        assertEq(L2, L2Fixed, "small L flag matches control");
        assertTrue(man2 > 0, "nonzero sqrt mantissa");
        console2.log("no-trim-or-small mantissa");
        console2.log(man2);
        console2.log("no-trim-or-small exponent");
        console2.log(int256(off2) - 8192);
    }
}
