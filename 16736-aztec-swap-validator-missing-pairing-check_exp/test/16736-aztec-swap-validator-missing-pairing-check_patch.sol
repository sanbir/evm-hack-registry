// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity >=0.5.0 <0.6.0;

// The PATCHED copy of the PoC's contracts (patch/fix.diff): `Swap` gains the
// pairing check AZTEC re-added in aztec-v1 commit e9ddc568 (per-note x_j scaling,
// sigma/gamma accumulators, validatePairing(0x84)). Everything else, including the
// `Exploit` and the forged proof it submits, is byte-for-byte the vulnerable file.
import "../patch/src/test/16736-aztec-swap-validator-missing-pairing-check.sol";

// Patch verification for finding 16736 (Swap validator missing the pairing check).
// The control (the forged proof is accepted by the original Swap) is the PoC's own
// tests: test_vulnerable_accepts_forged_notes in
// test/16736-aztec-swap-validator-missing-pairing-check_exp.sol.
//
// solc 0.5.11 cannot import forge-std, so the tests use require() like the PoC.
//
// Run offline: cd 16736-aztec-swap-validator-missing-pairing-check_exp && forge test --offline -vv
contract SwapPairingPatchTest {
    uint256 constant Gx = 1;
    uint256 constant Gy = 2;
    // AZTEC's CRS h point (same as the PoC).
    uint256 constant Hx = 0x00164b60d0fa1eab5d56d9653aed9dc7f7473acbe61df67134c705638441c4b9;
    uint256 constant Hy = 0x2bb1b9b55ffdcf2d7254dfb9be2cb4e908611b4adeb4b838f0442fce79416cf0;
    uint256 constant R  = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;
    // AZTEC's real trusted-setup t2 (same as the PoC's crs()).
    uint256 constant T2x0 = 0x0118c4d5b837bcc2bc89b5b398b5974e9f5944073b32078b7e231fec938883b0;
    uint256 constant T2x1 = 0x260e01b251f6f1c7e7ff4e580791dee8ea51d87a358e038b4efe30fac09383c1;
    uint256 constant T2y0 = 0x22febda3c0c0632a56475b4214e5615e11e6dd3f96e6cea2854a87d4dacc5e55;
    uint256 constant T2y1 = 0x04fc6369f7110fe3d25156c1bb9a72859cf2a04641f99ba4ee413c80da6a5fe4;

    // A test trusted setup with a KNOWN secret y, so the test can issue honest notes.
    // The validator takes t2 as a parameter on purpose ("we don't hard-code t2 so that
    // contracts that call this library can use different trusted setups").
    // TEST_T2 = y * G2 for y = TEST_Y, computed off-chain with @noble/curves bn254
    // (c0, c1 limb order, as AZTEC's crs expects).
    uint256 constant TEST_Y = 12345678901234567890;
    uint256 constant TEST_T2x0 = 0x0e8329e66d33e4252cf2975c41869906b78bd7af3f4a37296d0329eff62279de;
    uint256 constant TEST_T2x1 = 0x0a5aa0f90bc984d828fc4926295418977785f9f9b443c3e374fa1be5a2e1b36b;
    uint256 constant TEST_T2y0 = 0x0ffbcc4c494cf1ffd08dcc50741411b89a469dba596b179cb7b491e0ba58696c;
    uint256 constant TEST_T2y1 = 0x159f41a236a4e7432f1848887cc19cf9e43f31512828e586814629b69e613893;

    struct Notes {
        uint256[4] k;   // note values (k[2] = k[0], k[3] = k[1]: the swap match)
        uint256[4] a;   // note viewing keys
        uint256[4] kap; // prover blinding for k (kap[2] = kap[0], kap[3] = kap[1])
        uint256[4] alp; // prover blinding for a
        uint256[4] gx; uint256[4] gy; // gamma_i
        uint256[4] sx; uint256[4] sy; // sigma_i
    }

    // ------------------------------------------------------------------ tests

    /// Same attack, patched Swap: Exploit.run() submits the identical forged proof.
    /// The patched validator rejects it, so run() reverts on its own
    /// require(ok, "vulnerable Swap rejected the forged proof") and no fabricated
    /// note is ever returned as a registry-admissible output.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        (bool ok, bytes memory ret) = address(exploit).call(abi.encodeWithSignature("run()"));
        require(!ok, "run() succeeded against the patched Swap");
        require(isErrorString(ret, "vulnerable Swap rejected the forged proof"), "unexpected revert reason");
        require(!exploit.forgedNotesAdmitted(), "forged notes admitted");

        // The patched Swap itself, given the exploit's exact proof (sender = the
        // exploit), returns no proofOutputs: it reverts with AZTEC error 400 in the
        // restored validatePairing, which runs before the challenge check. The forged
        // notes use the plain generator G, so sigma_acc is not gamma_acc^y for the
        // setup's y and the pairing product is not 1.
        Notes memory n = forgedNotes();
        bytes memory proof = encodeProof(address(exploit), n, false);
        bytes memory out;
        (ok, out) = address(exploit.vulnerable()).staticcall(
            abi.encodeWithSignature("validateSwap(bytes,address,uint256[6])", proof, address(exploit), aztecCrs()));
        require(!ok, "patched Swap accepted the exploit's proof");
        require(out.length == 32 && abi.decode(out, (uint256)) == 400, "expected AZTEC error 400 (pairing)");
    }

    /// An attacker who adapts the forgery to the patched transcript (B_i scaled by
    /// x_i, so the Fiat-Shamir challenge reconstructs) is stopped by the pairing:
    /// the notes still use the plain generator G, not trusted-setup points, so
    /// e(sigma_acc, g2) * e(gamma_acc, t2) != 1 and the validator reverts with 400.
    function test_patched_adaptedForgeryRejectedByPairing() public {
        Swap patched = new Swap();
        Notes memory n = forgedNotes();
        bytes memory proof = encodeProof(address(this), n, true);

        (bool ok, bytes memory out) = address(patched).staticcall(
            abi.encodeWithSignature("validateSwap(bytes,address,uint256[6])", proof, address(this), aztecCrs()));
        require(!ok, "patched Swap accepted the adapted forgery");
        require(out.length == 32 && abi.decode(out, (uint256)) == 400, "expected AZTEC error 400 (pairing)");
    }

    /// The patched Swap still validates an honest swap: four notes issued under a
    /// trusted setup (sigma_i = gamma_i^y, sigma_i = gamma_i^k_i * h^a_i) are accepted
    /// and the output notes are emitted. The same honest proof checked against a
    /// different setup (AZTEC's t2) fails the pairing: the check binds the setup.
    function test_patched_honestSwapAccepted() public {
        Swap patched = new Swap();
        Notes memory n = honestNotes();
        bytes memory proof = encodeProof(address(this), n, true);

        (bool ok, bytes memory proofOutputs) = address(patched).staticcall(
            abi.encodeWithSignature("validateSwap(bytes,address,uint256[6])", proof, address(this), testCrs()));
        require(ok, "patched Swap rejected an honest swap proof");
        require(contains(proofOutputs, compress(n.sx[2], n.sy[2])), "output note 2 missing");
        require(contains(proofOutputs, compress(n.sx[1], n.sy[1])), "output note 1 missing");

        (ok,) = address(patched).staticcall(
            abi.encodeWithSignature("validateSwap(bytes,address,uint256[6])", proof, address(this), aztecCrs()));
        require(!ok, "honest notes of another setup accepted under AZTEC's t2");
    }

    // ------------------------------------------------------------- note sets

    // The PoC's forged notes: gamma = G (plain generator), sigma = G^k * H^a.
    function forgedNotes() internal view returns (Notes memory n) {
        setScalars(n);
        for (uint256 i = 0; i < 4; i++) {
            n.gx[i] = Gx; n.gy[i] = Gy;
            (n.sx[i], n.sy[i]) = commit(Gx, Gy, n.k[i], n.a[i]);
        }
    }

    // Honest notes under the test setup: gamma = h^(a / (y - k)), so
    // sigma = gamma^k * h^a = gamma^y.
    function honestNotes() internal view returns (Notes memory n) {
        setScalars(n);
        for (uint256 i = 0; i < 4; i++) {
            uint256 e = mulmod(n.a[i], inv(addmod(TEST_Y, R - n.k[i], R)), R);
            (n.gx[i], n.gy[i]) = ecMul(Hx, Hy, e);
            (n.sx[i], n.sy[i]) = commit(n.gx[i], n.gy[i], n.k[i], n.a[i]);
            (uint256 yx, uint256 yy) = ecMul(n.gx[i], n.gy[i], TEST_Y);
            require(yx == n.sx[i] && yy == n.sy[i], "honest note: sigma != gamma^y");
        }
    }

    // Same values and blinding factors as the PoC's _computeNoteWords.
    function setScalars(Notes memory n) internal pure {
        n.k[0] = 100; n.k[1] = 1000000000000000000; n.k[2] = n.k[0]; n.k[3] = n.k[1];
        n.a[0] = 3; n.a[1] = 5; n.a[2] = 7; n.a[3] = 11;
        n.kap[0] = 13; n.kap[1] = 17; n.kap[2] = n.kap[0]; n.kap[3] = n.kap[1];
        n.alp[0] = 19; n.alp[1] = 23; n.alp[2] = 29; n.alp[3] = 31;
    }

    // --------------------------------------------------------- proof builder

    // AZTEC Swap proofData: header, four notes [kbar, abar, gamma, sigma], four
    // owners, and the PoC's verbatim metadata tail. scaled = build the blinding
    // factors the patched verifier recomputes (B_i scaled by x_i for i > 0);
    // !scaled = the vulnerable verifier's transcript (the PoC's forged proof).
    function encodeProof(address sender, Notes memory n, bool scaled) internal view returns (bytes memory proofData) {
        uint256 challenge = computeChallenge(sender, n, scaled);
        proofData = abi.encodePacked(challenge, uint256(0xa0), uint256(0x3c0), uint256(0x460), uint256(4));
        for (uint256 i = 0; i < 4; i++) {
            proofData = abi.encodePacked(
                proofData,
                addmod(n.kap[i], mulmod(challenge, n.k[i], R), R),
                addmod(n.alp[i], mulmod(challenge, n.a[i], R), R),
                n.gx[i], n.gy[i], n.sx[i], n.sy[i]
            );
        }
        uint256 ownerWord = uint256(uint160(sender));
        proofData = abi.encodePacked(proofData, uint256(4), ownerWord, ownerWord, ownerWord, ownerWord);
        proofData = abi.encodePacked(proofData, metadataTail());
    }

    // challenge = keccak256(sender || (gamma_i, sigma_i)_i || (B_i)_i) mod r, hashed as
    // Swap.validateSwap does. B_i = gamma_i^kap_i * h^alp_i; in the patched verifier
    // note i > 0 is scaled by x_i (x_1 = keccak(commitments), x_{j+1} = keccak(x_j)).
    function computeChallenge(address sender, Notes memory n, bool scaled) internal view returns (uint256) {
        bytes memory commitments;
        uint256 i;
        for (i = 0; i < 4; i++) {
            commitments = abi.encodePacked(commitments, n.gx[i], n.gy[i], n.sx[i], n.sy[i]);
        }
        bytes32 h = keccak256(commitments);
        bytes memory bpart;
        for (i = 0; i < 4; i++) {
            uint256 kap = n.kap[i];
            uint256 alp = n.alp[i];
            if (scaled && i > 0) {
                uint256 x = uint256(h) % R;
                kap = mulmod(kap, x, R);
                alp = mulmod(alp, x, R);
                h = keccak256(abi.encodePacked(h));
            }
            (uint256 bx, uint256 by) = commit(n.gx[i], n.gy[i], kap, alp);
            bpart = abi.encodePacked(bpart, bx, by);
        }
        return uint256(keccak256(abi.encodePacked(bytes32(uint256(uint160(sender))), commitments, bpart))) % R;
    }

    function metadataTail() internal pure returns (bytes memory) {
        return hex"00000000000000000000000000000000000000000000000000000000000000e20000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000008000000000000000000000000000000000000000000000000000000000000000c1000000000000000000000000000000000000000000000000000000000000002102000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000210200000000000000000000000000000000000000000000000000000000000000000000";
    }

    function aztecCrs() internal pure returns (uint256[6] memory c) {
        c[0] = Hx; c[1] = Hy; c[2] = T2x0; c[3] = T2x1; c[4] = T2y0; c[5] = T2y1;
    }

    function testCrs() internal pure returns (uint256[6] memory c) {
        c[0] = Hx; c[1] = Hy; c[2] = TEST_T2x0; c[3] = TEST_T2x1; c[4] = TEST_T2y0; c[5] = TEST_T2y1;
    }

    // -------------------------------------------------------------- bn128 helpers

    function ecMul(uint256 x, uint256 y, uint256 s) internal view returns (uint256 rx, uint256 ry) {
        uint256[3] memory input;
        input[0] = x; input[1] = y; input[2] = s;
        uint256[2] memory out;
        bool ok;
        assembly { ok := staticcall(gas, 7, input, 0x60, out, 0x40) }
        require(ok, "ecMul failed");
        return (out[0], out[1]);
    }

    function ecAdd(uint256 x1, uint256 y1, uint256 x2, uint256 y2) internal view returns (uint256 rx, uint256 ry) {
        uint256[4] memory input;
        input[0] = x1; input[1] = y1; input[2] = x2; input[3] = y2;
        uint256[2] memory out;
        bool ok;
        assembly { ok := staticcall(gas, 6, input, 0x80, out, 0x40) }
        require(ok, "ecAdd failed");
        return (out[0], out[1]);
    }

    // P^s * H^t
    function commit(uint256 px, uint256 py, uint256 s, uint256 t) internal view returns (uint256, uint256) {
        (uint256 ax, uint256 ay) = ecMul(px, py, s);
        (uint256 bx, uint256 by) = ecMul(Hx, Hy, t);
        return ecAdd(ax, ay, bx, by);
    }

    // v^(r-2) mod r
    function inv(uint256 v) internal pure returns (uint256 result) {
        result = 1;
        uint256 base = v % R;
        uint256 e = R - 2;
        while (e > 0) {
            if (e & 1 == 1) result = mulmod(result, base, R);
            base = mulmod(base, base, R);
            e >>= 1;
        }
    }

    function compress(uint256 x, uint256 y) internal pure returns (bytes32) {
        if (y & 1 == 1) {
            x = x | 0x8000000000000000000000000000000000000000000000000000000000000000;
        }
        return bytes32(x);
    }

    // Error(string) revert data == msg. solc 0.5 leaves the string's padding bytes
    // dirty, so compare the selector, offset, length and message bytes only.
    function isErrorString(bytes memory data, string memory message) internal pure returns (bool) {
        bytes memory expected = abi.encodeWithSignature("Error(string)", message);
        uint256 len = 4 + 64 + bytes(message).length;
        if (data.length < len || data.length != expected.length) return false;
        for (uint256 i = 0; i < len; i++) {
            if (data[i] != expected[i]) return false;
        }
        return true;
    }

    function contains(bytes memory haystack, bytes32 needle) internal pure returns (bool) {
        if (haystack.length < 32) return false;
        for (uint256 i = 0; i + 32 <= haystack.length; i++) {
            bool eq = true;
            for (uint256 j = 0; j < 32; j++) {
                if (haystack[i + j] != needle[j]) { eq = false; break; }
            }
            if (eq) return true;
        }
        return false;
    }
}
