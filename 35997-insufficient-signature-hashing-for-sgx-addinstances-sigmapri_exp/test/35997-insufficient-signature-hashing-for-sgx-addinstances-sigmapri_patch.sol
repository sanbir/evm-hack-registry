// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SgxVerifier.addInstances()
// hashes "ADD_INSTANCES", block.chainid, address(this), newInstance and extraInstances,
// as Taiko PR 15514 does. Everything else is byte-for-byte the vulnerable file,
// including the Exploit, its embedded signature and the attack it runs.
import {
    Exploit,
    Terms,
    RewardToken,
    SgxVerifier
} from "../patch/src/test/35997-insufficient-signature-hashing-for-sgx-addinstances-sigmapri.sol";

// Patch verification for finding 35997 (addInstances signature does not bind newInstance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35997-insufficient-signature-hashing-for-sgx-addinstances-sigmapri_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35997PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 constant SIGNER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address constant VERIFIER = 0x671D353A77015fA0B747f24eb2a50b0E3340BD1d;
    address constant HONEST = 0x000000000000000000000000000000000000B0B5;

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
    }

    function _sign(SgxVerifier verifier, address newInstance, address[] memory extras)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest =
            keccak256(abi.encode("ADD_INSTANCES", block.chainid, address(verifier), newInstance, extras));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, digest);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched verifier: the signer's signature over the empty extra list does
    /// not name the attacker, so addInstances recovers a different address and reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        assertEq(address(e), EXPLOIT, "exploit");
        assertEq(address(e.verifier()), VERIFIER, "verifier");

        vm.expectRevert(SgxVerifier.SGX_INVALID_INSTANCE.selector);
        e.run();
        assertEq(e.registered(), 0, "not registered");
        assertEq(e.payout(), 0, "no payout");
        assertEq(e.token().balanceOf(address(e)), 0, "attacker got no TKO");

        // Step by step on the same verifier: seed and fund it, then submit the
        // embedded signature with the attacker as newInstance.
        SgxVerifier verifier = e.verifier();
        RewardToken token = e.token();
        verifier.seed(Terms.ID, Terms.SIGNER);
        verifier.fund(Terms.REWARD);
        address[] memory extras = new address[](0);
        bytes memory sig = e.signature();

        vm.expectRevert(SgxVerifier.SGX_INVALID_INSTANCE.selector);
        verifier.addInstances(Terms.ID, address(e), extras, sig);
        assertEq(verifier.instanceOf(Terms.ID), Terms.SIGNER, "instance 1 is still the signer");

        vm.prank(address(e));
        vm.expectRevert(bytes("instance"));
        verifier.claim(Terms.ID);
        assertEq(token.balanceOf(address(verifier)), Terms.REWARD, "verifier keeps 1000 TKO");
        assertEq(token.balanceOf(address(e)), 0, "attacker still has 0 TKO");
    }

    /// Key rotation still works: a signature that names the replacement installs exactly
    /// that address, which can then claim the payout. The same signature cannot install
    /// anyone else.
    function test_patched_signedRotationStillWorks() public {
        RewardToken token = new RewardToken();
        SgxVerifier verifier = new SgxVerifier(token);
        verifier.seed(Terms.ID, Terms.SIGNER);
        verifier.fund(Terms.REWARD);
        address[] memory extras = new address[](0);
        bytes memory sig = _sign(verifier, HONEST, extras);

        vm.expectRevert(SgxVerifier.SGX_INVALID_INSTANCE.selector);
        verifier.addInstances(Terms.ID, ATTACKER, extras, sig);
        assertEq(verifier.instanceOf(Terms.ID), Terms.SIGNER, "attacker not installed");

        uint256[] memory ids = verifier.addInstances(Terms.ID, HONEST, extras, sig);
        assertEq(ids.length, 0, "no extra instances");
        assertEq(verifier.instanceOf(Terms.ID), HONEST, "signed replacement installed");

        vm.prank(HONEST);
        uint256 payout = verifier.claim(Terms.ID);
        emit log_named_uint("honest payout", payout);
        assertEq(payout, Terms.REWARD, "payout");
        assertEq(token.balanceOf(HONEST), Terms.REWARD, "honest instance paid");
    }

    /// Domain separation: a valid rotation signature for one verifier is rejected by another.
    function test_patched_signatureBoundToVerifier() public {
        RewardToken token = new RewardToken();
        SgxVerifier a = new SgxVerifier(token);
        SgxVerifier b = new SgxVerifier(token);
        a.seed(Terms.ID, Terms.SIGNER);
        b.seed(Terms.ID, Terms.SIGNER);
        address[] memory extras = new address[](0);
        bytes memory sigForA = _sign(a, HONEST, extras);

        vm.expectRevert(SgxVerifier.SGX_INVALID_INSTANCE.selector);
        b.addInstances(Terms.ID, HONEST, extras, sigForA);
        assertEq(b.instanceOf(Terms.ID), Terms.SIGNER, "b unchanged");

        a.addInstances(Terms.ID, HONEST, extras, sigForA);
        assertEq(a.instanceOf(Terms.ID), HONEST, "a rotated");
    }
}
