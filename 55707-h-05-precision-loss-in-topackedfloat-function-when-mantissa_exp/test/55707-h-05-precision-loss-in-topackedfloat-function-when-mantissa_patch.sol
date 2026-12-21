// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): toPackedFloat forces
// L-size when the mantissa has more than 38 digits, the fix Forte shipped in
// float128 PR #42 / commit d6da288. Exploit and the attack it runs are otherwise
// the same as the vulnerable file.
import "../patch/src/test/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa.sol";

// Patch verification for finding 55707 (toPackedFloat precision loss on 39-71 digit mantissas).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa_exp.sol.
//
// Run offline: forge test --offline -vv
contract H05PackedFloatPatchTest is Test {
    uint256 constant L_FLAG = 0x2000000000000000000000000000000000000000000000000000000000000;
    uint256 constant SIGN_FLAG = 0x1000000000000000000000000000000000000000000000000000000000000;

    /// Same attack, patched encoder: 2^235 at exponent -51 is stored as L, so the
    /// PoC's 38-digit assertion reverts. A direct encode of the same input keeps
    /// every significant digit.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VulnerableFloat128 lib = exploit.lib();

        vm.expectRevert(bytes("buggy encode must force M-size (38 digits)"));
        exploit.run();

        int256 man = int256(uint256(1) << 235);
        int256 expo = -51;
        packedFloat encoded = lib.toPackedFloat(man, expo);
        (int256 manDecode, int256 expDecode) = lib.decode(encoded);

        assertEq(lib.findNumberOfDigits(uint256(manDecode)), 72, "forced to L-size");
        assertEq(expDecode, -52, "exponent adjusted by multiplier 33-34");
        assertTrue(packedFloat.unwrap(encoded) & L_FLAG != 0, "L flag set");
        assertEq(_reverseNormalize(manDecode, expDecode, expo), man, "no significant digits lost");
        assertEq(manDecode / 10, man, "L mantissa is 2^235 * 10");
    }

    /// Honest encodes through the patched function still work: already-normalized
    /// M and L values, a short mantissa that must expand, the finding's 39-digit
    /// case, and a negative mid-range mantissa.
    function test_patched_honestEncodesKeepPrecision() public {
        VulnerableFloat128 lib = new VulnerableFloat128();
        _assertNormalizedMAndL(lib);
        _assertShortAndMidRange(lib);
    }

    function _assertNormalizedMAndL(VulnerableFloat128 lib) internal {
        int256 m38 = 1e37;
        packedFloat encM = lib.toPackedFloat(m38, -20);
        (int256 manM, int256 expM) = lib.decode(encM);
        assertEq(manM, m38, "M mantissa unchanged");
        assertEq(expM, -20, "M exponent unchanged");
        assertEq(packedFloat.unwrap(encM) & L_FLAG, 0, "M stays M");
        assertEq(_reverseNormalize(manM, expM, -20), m38, "M reverse-normalize");

        int256 m72 = 1e71;
        packedFloat encL = lib.toPackedFloat(m72, -10);
        (int256 manL, int256 expL) = lib.decode(encL);
        assertEq(manL, m72, "L mantissa unchanged");
        assertEq(expL, -10, "L exponent unchanged");
        assertTrue(packedFloat.unwrap(encL) & L_FLAG != 0, "L stays L");
    }

    function _assertShortAndMidRange(VulnerableFloat128 lib) internal {
        packedFloat encShort = lib.toPackedFloat(12345, 0);
        (int256 manShort, int256 expShort) = lib.decode(encShort);
        assertEq(manShort, 12345 * 1e33, "short mantissa expanded to 38 digits");
        assertEq(expShort, -33, "short exponent shifted");
        assertEq(_reverseNormalize(manShort, expShort, 0), 12345, "short reverse-normalize");

        int256 man39 = int256(uint256(1) << 127);
        packedFloat enc39 = lib.toPackedFloat(man39, -19);
        (int256 man39d, int256 exp39d) = lib.decode(enc39);
        assertEq(lib.findNumberOfDigits(uint256(man39d)), 72, "39-digit input forced to L");
        assertEq(_reverseNormalize(man39d, exp39d, -19), man39, "39-digit reverse-normalize");

        int256 manNeg = -int256(uint256(1) << 235);
        packedFloat encNeg = lib.toPackedFloat(manNeg, -51);
        (int256 manNegD, int256 expNegD) = lib.decode(encNeg);
        assertTrue(packedFloat.unwrap(encNeg) & SIGN_FLAG != 0, "sign bit set");
        assertEq(manNegD, -((int256(uint256(1) << 235)) * 10), "negative L mantissa");
        assertEq(_reverseNormalize(manNegD, expNegD, -51), manNeg, "negative reverse-normalize");
    }

    function _reverseNormalize(int256 manDecode, int256 expDecode, int256 expo) internal pure returns (int256 recovered) {
        recovered = manDecode;
        int256 diff = expDecode - expo;
        if (diff > 0) {
            for (int256 i = 0; i < diff; i++) {
                recovered *= 10;
            }
        } else if (diff < 0) {
            for (int256 i = 0; i < -diff; i++) {
                recovered /= 10;
            }
        }
    }
}
