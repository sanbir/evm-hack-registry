// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): checkMerkleRootAndVerifySignatures
// now carries the onlyBatcher gate, so only the batcher (in production: createNewTask, after
// Aligned Layer PR 801 made the check private) can verify signatures and debit balances.
import "../patch/src/test/38363-public-visibility-on-checkmerklerootandverifysignatures-allo.sol";

/// The patched base with a batcher configured (production sets it in initialize()).
/// It does not override the patched check, so the tests exercise the patched function itself.
contract BatcherPaymentServiceWithBatcher is BatcherPaymentService {
    constructor(address _batcher) {
        batcher = _batcher;
    }
}

// Patch verification for finding 38363 (public checkMerkleRootAndVerifySignatures).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38363-public-visibility-on-checkmerklerootandverifysignatures-allo_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_38363_Patch is Test {
    address internal constant BATCHER = 0x000000000000000000000000000000000000bEEF;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    function _proof()
        internal
        pure
        returns (bytes32[] memory leaves, bytes32 root, BatcherPaymentService.SignatureData[] memory signatures)
    {
        leaves = new bytes32[](2);
        leaves[0] = keccak256("aligned-proof");
        leaves[1] = keccak256("aligned-pad");
        root = keccak256(abi.encodePacked(leaves[0], leaves[1]));
        signatures = new BatcherPaymentService.SignatureData[](1);
        signatures[0] = BatcherPaymentService.SignatureData({v: SIG_V, r: SIG_R, s: SIG_S, nonce: 0});
    }

    function _fundedService() internal returns (BatcherPaymentServiceWithBatcher svc) {
        svc = new BatcherPaymentServiceWithBatcher(BATCHER);
        vm.deal(address(this), PREPAID);
        svc.harness_priorDeposit{value: PREPAID}(USER);
    }

    /// Same Exploit, same run(): the public check now reverts "Only Batcher can call this
    /// function", so the signer's 500 ETH balance is never debited and nothing is marked drained.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.deal(address(exp), PREPAID);

        vm.expectRevert(bytes("Only Batcher can call this function"));
        exp.run();

        // The whole run unwinds: no service with a zeroed balance, no drained marker, and the
        // 500 ETH that would have been credited to the signer is still with the caller.
        assertEq(address(exp.svc()), address(0), "no service left behind");
        assertEq(address(exp.drained()), address(0), "no drained marker");
        assertEq(address(exp).balance, PREPAID, "500 ETH not consumed");

        emit log_named_decimal_uint("ETH still held by the exploit", address(exp).balance, 18);
    }

    /// The vulnerable step in isolation, on a funded patched service: an outsider replays the
    /// user's signature with feePerProof = the whole balance and is rejected; balance and nonce
    /// stay intact, so the batcher's own submission still works afterwards.
    function test_patched_outsiderCannotDebitSigner() public {
        BatcherPaymentServiceWithBatcher svc = _fundedService();
        (bytes32[] memory leaves, bytes32 root, BatcherPaymentService.SignatureData[] memory signatures) = _proof();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Only Batcher can call this function"));
        svc.checkMerkleRootAndVerifySignatures(leaves, root, signatures, PREPAID);

        assertEq(svc.user_balances(USER), PREPAID, "balance untouched");
        assertEq(svc.user_nonces(USER), 0, "nonce not burned");
        assertEq(address(svc).balance, PREPAID, "ETH held for the user");
    }

    /// Honest flow: the batcher submits the user's signature with a 1 ETH fee. The signature is
    /// verified, the fee is charged once, the nonce advances, and a replay is rejected.
    function test_patched_batcherChargesFee() public {
        BatcherPaymentServiceWithBatcher svc = _fundedService();
        (bytes32[] memory leaves, bytes32 root, BatcherPaymentService.SignatureData[] memory signatures) = _proof();

        vm.prank(BATCHER);
        svc.checkMerkleRootAndVerifySignatures(leaves, root, signatures, 1 ether);

        emit log_named_decimal_uint("user balance after batcher's 1 ETH fee", svc.user_balances(USER), 18);
        assertEq(svc.user_balances(USER), 499 ether, "fee charged once");
        assertEq(svc.user_nonces(USER), 1, "nonce advanced");

        vm.prank(BATCHER);
        vm.expectRevert(bytes("Invalid Nonce"));
        svc.checkMerkleRootAndVerifySignatures(leaves, root, signatures, 1 ether);
        assertEq(svc.user_balances(USER), 499 ether, "replay charges nothing");
    }
}
