// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Forwarder._verifySig
// requires the caller-supplied domainSeparator to equal getDomainSeparator(),
// which hashes block.chainid and address(this). Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie.sol";

// Patch verification for finding 56703 (Forwarder accepts a user-supplied domainSeparator).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie_exp.sol.
//
// Run offline: cd 56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie_exp && forge test --offline -vv
contract NextGenForwarderReplayPatchTest is Test {
    uint256 constant USER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    /// Same attack, patched Forwarder: DOMAIN_A is not this deployment's domain, so
    /// the first execute reverts and neither modeled chain pays the attacker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(vm.addr(USER_PK), e.USER(), "key matches USER");

        (uint8 vA, bytes32 rA, bytes32 sA) = vm.sign(USER_PK, e.digestFor(address(e.eurfA()), 0));
        (uint8 vB, bytes32 rB, bytes32 sB) = vm.sign(USER_PK, e.digestFor(address(e.eurfB()), 0));
        e.setDualSig(abi.encodePacked(rA, sA, vA), abi.encodePacked(rB, sB, vB));

        vm.expectRevert(bytes("NGEUR Forwarder: invalid domain separator"));
        e.run();

        assertEq(e.eurfA().balanceOf(e.USER()), e.AMOUNT(), "user keeps A");
        assertEq(e.eurfB().balanceOf(e.USER()), e.AMOUNT(), "user keeps B");
        assertEq(e.eurfA().balanceOf(e.ATTACKER()), 0, "attacker got nothing on A");
        assertEq(e.eurfB().balanceOf(e.ATTACKER()), 0, "attacker got nothing on B");
        assertEq(e.fwdA().nonces(e.USER()), 0, "nonce A unused");
        assertEq(e.fwdB().nonces(e.USER()), 0, "nonce B unused");
    }

    /// An honest gasless transfer still works when the user signs under this
    /// Forwarder's on-chain domain (chain id + verifying contract).
    function test_patched_honestMetaTxStillWorks() public {
        EURF eurf = new EURF();
        Forwarder fwd = new Forwarder(address(eurf));
        eurf.setTrustedForwarder(address(fwd));

        address user = vm.addr(USER_PK);
        address recipient = address(0xB0B);
        uint256 amount = 1000 ether;
        eurf.mint(user, amount);

        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", recipient, amount);
        bytes32 typeHash = keccak256("ForwardRequest");
        bytes32 structHash = keccak256(
            abi.encodePacked(
                typeHash,
                abi.encode(user, address(eurf), uint256(0), uint256(500_000), uint256(0), keccak256(data)),
                ""
            )
        );
        bytes32 domain = fwd.getDomainSeparator();
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domain, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER_PK, digest);

        Forwarder.ForwardRequest memory req = Forwarder.ForwardRequest({
            from: user,
            to: address(eurf),
            value: 0,
            gas: 500_000,
            nonce: 0,
            data: data
        });
        fwd.execute(req, domain, typeHash, "", abi.encodePacked(r, s, v));

        assertEq(eurf.balanceOf(recipient), amount, "recipient paid");
        assertEq(eurf.balanceOf(user), 0, "user spent");
        assertEq(fwd.nonces(user), 1, "nonce advanced");
    }
}
