// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SessionWallet signs each
// call as keccak256(payloadHash, callIdx), where payloadHash covers every call of the
// batch, the fix Sequence shipped in wallet-contracts-v3 PR #89. The Exploit runs the
// same attack; only its precomputed session signatures are the honest signer's
// signatures under the patched scheme (otherwise even the legitimate batch would fail).
import "../patch/src/test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session.sol";

// Patch verification for finding 63761 (Sequence H-02, partial session-signature replay).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session_exp.sol.
//
// Run offline: cd 63761-h-02-partial-signature-replayfrontrunning-attack-on-session_exp && forge test --offline -vv
contract PartialSessionReplayPatchTest is Test {
    uint256 constant SIGNER_KEY = 0xA11CE;
    address constant ATTACKER = address(0xA77AC);

    /// Same attack, patched wallet: the signed batch [A, B] still reverts on B, but the
    /// trimmed batch [A] + [SigA] no longer verifies, so nothing leaves the wallet.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        SessionWallet wallet = e.wallet();
        assertEq(token.balanceOf(address(wallet)), 100 ether, "setup: wallet funded");

        vm.expectRevert(SessionWallet.InvalidSignature.selector);
        e.run();

        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(wallet)), 100 ether, "wallet keeps its 100 WETH");
        assertEq(wallet.nonce(), 0, "nonce untouched");
    }

    /// The Exploit's signatures are genuine for the full batch: on the patched wallet the
    /// batch passes signature validation and fails only because call B reverts.
    function test_patched_fullBatchSigsVerifyOnlyAsWholeBatch() public {
        Exploit e = new Exploit();
        SessionWallet wallet = e.wallet();
        (SessionWallet.Call[] memory calls2, bytes[] memory sigs2) = _exploitBatch(e);

        vm.expectRevert(abi.encodeWithSelector(SessionWallet.Reverted.selector, 1));
        wallet.execute(calls2, sigs2);

        // Trimmed to its prefix, the same signature no longer recovers the session signer.
        SessionWallet.Call[] memory calls1 = new SessionWallet.Call[](1);
        calls1[0] = calls2[0];
        bytes[] memory sigs1 = new bytes[](1);
        sigs1[0] = sigs2[0];
        vm.expectRevert(SessionWallet.InvalidSignature.selector);
        wallet.execute(calls1, sigs1);
        assertEq(e.token().balanceOf(address(wallet)), 100 ether, "wallet intact");
    }

    /// Honest use still works: the session signer signs a two-call batch, it executes
    /// atomically and consumes the nonce; the same signatures cannot be replayed.
    function test_patched_signedBatchExecutes() public {
        MockToken token = new MockToken();
        SessionWallet wallet = new SessionWallet(vm.addr(SIGNER_KEY), token);
        token.mint(address(wallet), 100 ether);

        SessionWallet.Call[] memory calls = new SessionWallet.Call[](2);
        calls[0] = SessionWallet.Call(
            address(token), 0, abi.encodeWithSelector(MockToken.transfer.selector, address(0xB0B), 40 ether), 0
        );
        calls[1] = SessionWallet.Call(
            address(token), 0, abi.encodeWithSelector(MockToken.transfer.selector, address(0xCA401), 60 ether), 0
        );
        bytes[] memory sigs = _sign(wallet, 0, calls);

        wallet.execute(calls, sigs);
        assertEq(token.balanceOf(address(0xB0B)), 40 ether, "call 0 executed");
        assertEq(token.balanceOf(address(0xCA401)), 60 ether, "call 1 executed");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet paid out");
        assertEq(wallet.nonce(), 1, "nonce consumed");

        // Replaying the batch at the next nonce fails.
        vm.expectRevert(SessionWallet.InvalidSignature.selector);
        wallet.execute(calls, sigs);

        // A single-call batch signed as such works too.
        token.mint(address(wallet), 5 ether);
        SessionWallet.Call[] memory one = new SessionWallet.Call[](1);
        one[0] = calls[0];
        one[0].data = abi.encodeWithSelector(MockToken.transfer.selector, address(0xB0B), 5 ether);
        wallet.execute(one, _sign(wallet, 1, one));
        assertEq(token.balanceOf(address(0xB0B)), 45 ether, "single call executed");
        assertEq(wallet.nonce(), 2, "nonce consumed again");
    }

    function _exploitBatch(Exploit e)
        internal
        view
        returns (SessionWallet.Call[] memory calls2, bytes[] memory sigs2)
    {
        calls2 = new SessionWallet.Call[](2);
        calls2[0] = SessionWallet.Call(
            address(e.token()), 0, abi.encodeWithSelector(MockToken.transfer.selector, ATTACKER, 100 ether), 0
        );
        calls2[1] = SessionWallet.Call(address(e.reverter()), 0, abi.encodeWithSelector(Reverter.alwaysRevert.selector), 0);
        sigs2 = new bytes[](2);
        sigs2[0] = abi.encodePacked(e.R0(), e.S0(), e.V0());
        sigs2[1] = abi.encodePacked(e.R1(), e.S1(), e.V1());
    }

    function _sign(SessionWallet wallet, uint256 nonce_, SessionWallet.Call[] memory calls)
        internal
        view
        returns (bytes[] memory sigs)
    {
        sigs = new bytes[](calls.length);
        for (uint256 i = 0; i < calls.length; i++) {
            bytes32 callHash = wallet.hashPayloadCallIdx(wallet.space(), nonce_, i, calls);
            bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", callHash));
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_KEY, digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }
    }
}
