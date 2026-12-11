// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Settlement.verifySignature()
// hashes from_chain together with txid, from_handler, to_handler and status, as the
// Code4rena H-14 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac.sol";

// Patch verification for finding 49147 (Chakra H-14, from_chain missing from the
// callback signature). The control (the attack succeeds on the original code) is the
// PoC's own test, test/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49147PatchTest is Test {
    uint256 internal constant PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    uint256 internal constant TXID = 7;
    uint256 internal constant FROM_HANDLER = 42;
    uint256 internal constant ESCROW = 10 ether;
    address internal constant USER = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched Settlement: the commitment over the digest without from_chain
    /// no longer verifies, so the forged "evil" callback reverts and run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Token token = exploit.token();
        Settlement settlement = exploit.settlement();

        vm.expectRevert(bytes("Invalid signature"));
        exploit.run();

        // The forged callback never stored Failed and nothing was left stuck.
        (Settlement.CrossChainMsgStatus status,,) = settlement.create_cross_txs(TXID);
        assertEq(uint8(status), uint8(Settlement.CrossChainMsgStatus.Pending), "no Failed status");
        assertEq(token.balanceOf(address(settlement)), 0, "nothing locked");
        assertEq(exploit.statusAfter(), 0, "run rolled back");
    }

    /// The attack steps one by one against the Exploit's own (patched) settlement: the
    /// forged chain is rejected, the tx stays Pending, and the callback the validator
    /// attested (from_chain = ethereum) still releases the 10 CKR to the user.
    function test_patched_forgedChainRejectedAndEscrowReleases() public {
        Exploit exploit = new Exploit();
        Token token = exploit.token();
        Handler handler = exploit.handler();
        Settlement settlement = exploit.settlement();

        token.mint(address(this), ESCROW);
        token.approve(address(settlement), ESCROW);
        settlement.escrow(TXID, USER, ESCROW);

        // The attacker replays the old commitment (no chain string) with from_chain = evil.
        bytes memory oldCommitment = abi.encodePacked(
            keccak256(abi.encodePacked(TXID, FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success))
        );
        vm.expectRevert(bytes("Invalid signature"));
        settlement.receive_cross_chain_callback(
            TXID, "evil", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success, 1, oldCommitment
        );
        (Settlement.CrossChainMsgStatus status,,) = settlement.create_cross_txs(TXID);
        assertEq(uint8(status), uint8(Settlement.CrossChainMsgStatus.Pending), "still Pending");

        // The validator's commitment now covers ethereum; replaying it with evil fails too.
        bytes memory commitment = abi.encodePacked(
            keccak256(
                abi.encodePacked(
                    TXID, "ethereum", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success
                )
            )
        );
        vm.expectRevert(bytes("Invalid signature"));
        settlement.receive_cross_chain_callback(
            TXID, "evil", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success, 1, commitment
        );

        // The honest callback goes through and pays the user.
        settlement.receive_cross_chain_callback(
            TXID, "ethereum", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success, 1, commitment
        );
        (status,,) = settlement.create_cross_txs(TXID);
        assertEq(uint8(status), uint8(Settlement.CrossChainMsgStatus.Success), "Success");
        assertEq(token.balanceOf(USER), ESCROW, "user received 10 CKR");
        assertEq(token.balanceOf(address(settlement)), 0, "settlement empty");
    }

    /// With a real ECDSA validator: a signature over the ethereum callback cannot be
    /// front-run with another chain string, and the honest submission releases the escrow.
    function test_patched_signedCallbackCannotBeRedirected() public {
        Token token = new Token();
        Handler handler = new Handler();
        SignatureVerifier verifier = new SignatureVerifier(vm.addr(PK));
        Settlement settlement = new Settlement(token, handler, verifier);
        token.mint(address(this), ESCROW);
        token.approve(address(settlement), ESCROW);
        settlement.escrow(TXID, USER, ESCROW);

        bytes32 messageHash = keccak256(
            abi.encodePacked(TXID, "ethereum", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success)
        );
        bytes32 ethHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PK, ethHash);
        bytes memory sig = abi.encode(r, s, v);

        // Front-run with the validator's signature and a forged chain: rejected.
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("Invalid signature"));
        settlement.receive_cross_chain_callback(
            TXID, "evil", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success, 1, sig
        );

        settlement.receive_cross_chain_callback(
            TXID, "ethereum", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success, 1, sig
        );
        assertEq(token.balanceOf(USER), ESCROW, "user received 10 CKR");
        assertEq(token.balanceOf(address(settlement)), 0, "settlement empty");

        // The tx is settled; a second callback is refused.
        vm.expectRevert(Settlement.AlreadySettled.selector);
        settlement.receive_cross_chain_callback(
            TXID, "ethereum", FROM_HANDLER, address(handler), Settlement.CrossChainMsgStatus.Success, 1, sig
        );
    }
}
