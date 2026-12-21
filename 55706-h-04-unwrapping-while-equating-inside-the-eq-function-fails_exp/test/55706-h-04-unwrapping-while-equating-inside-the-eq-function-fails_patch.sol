// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Float128.eq keeps the
// bitwise unwrap check, then aligns mixed M/L encodings the way Forte shipped in
// float128 PR #35. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/55706-h-04-unwrapping-while-equating-inside-the-eq-function-fails.sol";

// Patch verification for finding 55706 (Float128.eq ignores dual M/L encodings).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55706-h-04-unwrapping-while-equating-inside-the-eq-function-fails_exp.sol.
//
// Run offline: forge test --offline -vv
contract H04PatchTest is Test {
    uint256 constant PACKED_L = 57397893746390593330843002609134450905171641873901357473538499055192046043136;
    uint256 constant PACKED_M = 57634551253070896831007164474234001986302524716082690413926794286165257093120;
    uint256 constant PACKED_TWO_M = 57634551253070896831007164474234001986312524716082690413926794286165257093120;
    uint256 constant PACKED_NEG_M = 57636318100135675215336747771734744904818352199979566032884915892366549712896;
    uint256 constant PACKED_NEG_L = 57399660593455371715172585906635193823687469357798233092496620661393338662912;

    /// Same attack, patched eq: the L and M encodings of 1.0 now compare equal, so
    /// the PoC's require(isEqual == false) reverts and the false-inequality harm
    /// does not happen.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VulnerableFloat128 lib = e.lib();
        packedFloat a = packedFloat.wrap(PACKED_L);
        packedFloat b = packedFloat.wrap(PACKED_M);

        vm.expectRevert(bytes("buggy eq must return false for dual encodings"));
        e.run();

        assertTrue(lib.eq(a, b), "patched eq must treat dual encodings of 1.0 as equal");
        (int256 m1, int256 e1) = lib.decode(a);
        (int256 m2, int256 e2) = lib.decode(b);
        assertEq(m1, int256(10 ** 71));
        assertEq(e1, -71);
        assertEq(m2, int256(10 ** 37));
        assertEq(e2, -37);
        assertTrue(packedFloat.unwrap(a) != packedFloat.unwrap(b), "bit patterns still differ");
    }

    /// Honest callers still get the right answers: identical encodings match,
    /// mixed M/L encodings of the same signed value match, and unequal values do not.
    function test_patched_eqComparesNumericalValues() public {
        VulnerableFloat128 lib = new VulnerableFloat128();
        packedFloat oneL = packedFloat.wrap(PACKED_L);
        packedFloat oneM = packedFloat.wrap(PACKED_M);
        packedFloat twoM = packedFloat.wrap(PACKED_TWO_M);
        packedFloat negM = packedFloat.wrap(PACKED_NEG_M);
        packedFloat negL = packedFloat.wrap(PACKED_NEG_L);

        assertTrue(lib.eq(oneL, oneL), "L encoding equals itself");
        assertTrue(lib.eq(oneM, oneM), "M encoding equals itself");
        assertTrue(lib.eq(oneL, oneM), "L and M encodings of 1.0");
        assertTrue(lib.eq(oneM, oneL), "comparison is symmetric");
        assertTrue(lib.eq(negL, negM), "L and M encodings of -1.0");
        assertFalse(lib.eq(oneM, twoM), "1.0 is not 2.0");
        assertFalse(lib.eq(oneL, twoM), "L 1.0 is not M 2.0");
        assertFalse(lib.eq(oneM, negM), "1.0 is not -1.0");
        assertFalse(lib.eq(oneL, negL), "L 1.0 is not L -1.0");

        (int256 m, int256 exp) = lib.decode(twoM);
        assertEq(m, int256(2 * 10 ** 37));
        assertEq(exp, -37);
    }
}
