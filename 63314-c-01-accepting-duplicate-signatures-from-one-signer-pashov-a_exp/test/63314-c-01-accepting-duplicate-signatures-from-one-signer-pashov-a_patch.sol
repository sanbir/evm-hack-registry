// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): validateMessage walks the
// sorted attestor list forward only and advances past every attestor it counts, the
// fix in SXT's deployed SubstrateSignatureValidator (etherscan.io 0xe9230d22...04a9f).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a.sol";

// Patch verification for finding 63314 (Pashov SXT C-01, duplicate signatures).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract SXTDuplicateSigPatchTest is Test {
    bytes32 constant MSG = keccak256("test");

    // Same signature material as the PoC / the finding: (r=1,s=3) and (r=2,s=4), v=27.
    function _sig(uint256 r_, uint256 s_)
        internal
        pure
        returns (bytes32 r, bytes32 s, uint8 v, address signer)
    {
        r = bytes32(r_);
        s = bytes32(s_);
        v = 27;
        signer = ecrecover(MSG, v, r, s);
    }

    function _arrays(uint256 n)
        internal
        pure
        returns (bytes32[] memory r, bytes32[] memory s, uint8[] memory v)
    {
        r = new bytes32[](n);
        s = new bytes32[](n);
        v = new uint8[](n);
    }

    /// Same attack, patched validator: the replayed signature is not counted a second
    /// time, validateMessage returns false and the Exploit's own require reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SubstrateSignatureValidator validator = exploit.validator();
        assertEq(validator.threshold(), 2, "setup: threshold 2");
        assertEq(validator.attestorsLength(), 2, "setup: 2 attestors");

        vm.expectRevert(bytes("duplicate sigs must pass threshold (bug)"));
        exploit.run();
        assertFalse(exploit.accepted(), "forged consensus not recorded");

        // The harm itself: one attestor's signature submitted twice no longer meets threshold 2.
        (bytes32[] memory r, bytes32[] memory s, uint8[] memory v) = _arrays(2);
        r[0] = exploit.R1();
        r[1] = exploit.R1();
        s[0] = exploit.S1();
        s[1] = exploit.S1();
        v[0] = exploit.V1();
        v[1] = exploit.V1();
        assertFalse(validator.validateMessage(exploit.message(), r, s, v), "duplicate signer rejected");
    }

    /// Honest flow: both distinct attestors sign, signatures submitted sorted by signer
    /// (as the deployed contract expects) -> threshold 2 is met.
    function test_patched_distinctAttestorsMeetThreshold() public {
        (,,, address a) = _sig(1, 3);
        (,,, address b) = _sig(2, 4);
        assertTrue(a != address(0) && b != address(0) && a != b, "distinct signers");

        // Signature material ordered by signer address (ascending), like the attestor list.
        bool aFirst = a < b;
        (uint256 rLo, uint256 sLo) = aFirst ? (uint256(1), uint256(3)) : (uint256(2), uint256(4));
        (uint256 rHi, uint256 sHi) = aFirst ? (uint256(2), uint256(4)) : (uint256(1), uint256(3));
        address[] memory attestors = new address[](2);
        attestors[0] = aFirst ? a : b;
        attestors[1] = aFirst ? b : a;
        SubstrateSignatureValidator validator = new SubstrateSignatureValidator(attestors, 2);

        (bytes32[] memory r, bytes32[] memory s, uint8[] memory v) = _arrays(2);
        (r[0], s[0], v[0],) = _sig(rLo, sLo);
        (r[1], s[1], v[1],) = _sig(rHi, sHi);
        assertTrue(validator.validateMessage(MSG, r, s, v), "2 distinct attestors meet threshold 2");

        // One honest signature is still not enough for threshold 2 ...
        (r, s, v) = _arrays(1);
        (r[0], s[0], v[0],) = _sig(1, 3);
        assertFalse(validator.validateMessage(MSG, r, s, v), "1 of 2 below threshold");

        // ... but it is with threshold 1.
        SubstrateSignatureValidator single = new SubstrateSignatureValidator(attestors, 1);
        assertTrue(single.validateMessage(MSG, r, s, v), "1 of 1 meets threshold 1");
    }
}
