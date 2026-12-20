// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): V3QuoteVerifier.verifyZkOutput
// reads the timestamp word at offset and rejects it when it is before CRL_ISSUED_AT, the
// on-chain form of the CRL last_update check Automata shipped in dcap-rs PR #13. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/53370-risc0-and-sp1-based-attestation-may-accept-expired-certifica.sol";

// Patch verification for finding 53370 (verifyZkOutput ignores the zkVM timestamp).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53370-risc0-and-sp1-based-attestation-may-accept-expired-certifica_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53370PatchTest is Test {
    bytes32 constant COLL_HASH = keccak256("current-crl-without-compromised-pck");

    function _proof(uint256 timestamp, bytes32 hash) internal pure returns (bytes memory) {
        bytes2 len = bytes2(uint16(32));
        bytes32 quoteOut = bytes32("quote");
        bytes32 ts = bytes32(timestamp);
        bytes32 pad = bytes32(0);
        bytes8 tail = bytes8(0);
        return abi.encodePacked(len, quoteOut, ts, pad, tail, hash);
    }

    /// Same attack, patched verifier: timestamp 500 is before the CRL issued at 2000,
    /// so submit reverts and the bounty stays in the entrypoint.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.verifier().embeddedTimestamp(e.proof()), 500, "setup: stale timestamp");
        assertEq(e.bounty().balanceOf(address(e.entry())), 10 ether, "setup: bounty funded");

        vm.expectRevert(bytes("collateral"));
        e.run();

        assertFalse(e.entry().accepted(address(e)), "caller not attested");
        assertEq(e.bounty().balanceOf(address(e)), 0, "attacker paid nothing");
        assertEq(e.bounty().balanceOf(address(e.entry())), 10 ether, "entrypoint keeps the bounty");
        assertEq(e.paid(), 0, "run() never recorded a payment");
    }

    /// A timestamp at the current CRL issue date still verifies, and the entrypoint
    /// still pays an honest caller. A mismatched hash is still rejected.
    function test_patched_freshTimestampStillPaysBounty() public {
        Bounty bounty = new Bounty();
        V3QuoteVerifier verifier = new V3QuoteVerifier(COLL_HASH);
        AttestationEntrypoint entry = new AttestationEntrypoint(verifier, bounty);
        bounty.mint(address(entry), 10 ether);

        bytes memory fresh = _proof(verifier.CRL_ISSUED_AT(), COLL_HASH);
        (bool ok, bytes memory output) = verifier.verifyZkOutput(fresh);
        assertTrue(ok, "fresh timestamp accepted");
        assertEq(output.length, 32, "quote output returned");

        entry.submit(fresh);
        assertTrue(entry.accepted(address(this)), "honest caller attested");
        assertEq(bounty.balanceOf(address(this)), 10 ether, "honest caller paid");
        assertEq(bounty.balanceOf(address(entry)), 0, "bounty transferred");

        bytes memory stale = _proof(500, COLL_HASH);
        (bool staleOk, bytes memory staleOut) = verifier.verifyZkOutput(stale);
        assertFalse(staleOk, "stale timestamp rejected");
        assertEq(string(staleOut), "stale timestamp", "stale reason");

        bytes memory badHash = _proof(verifier.CRL_ISSUED_AT(), keccak256("other-crl"));
        (bool hashOk,) = verifier.verifyZkOutput(badHash);
        assertFalse(hashOk, "hash mismatch still rejected");
        assertEq(verifier.embeddedTimestamp(fresh), verifier.CRL_ISSUED_AT(), "timestamp helper unchanged");
        assertTrue(verifier.checkCollateralHashes(2 + 32 + 72, fresh), "hash helper unchanged");
    }
}
