// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Wallet.executeTransactionFromOutside
// does `nonce += 1` before the transfer, the fix Clave shipped (`_incrementNonce(transaction.nonce)`
// in ClaveImplementation, fixes review commit bbc9b2e). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/50017-h-01-executetransactionfromoutside-does-not-increment-the-no.sol";

// Patch verification for finding 50017 (Clave outside execution does not bump the nonce).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/50017-h-01-executetransactionfromoutside-does-not-increment-the-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract NonceReplayPatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;
    address internal constant SIGNER = 0xA03ED8a2e824B880A3D0af7015E1480Be7E1b606;

    /// Same attack, patched Wallet: the first submission consumes nonce 0, so the replayed
    /// signature recovers a different address and run() reverts with "sig". The whole run is
    /// rolled back: the payee gets nothing extra and the wallet keeps its funds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        Wallet wallet = e.wallet();

        vm.expectRevert(bytes("sig"));
        e.run();

        assertEq(token.balanceOf(e.PAYEE()), 0, "payee was not paid twice");
        assertEq(wallet.nonce(), 0, "run rolled back");
        assertEq(e.replayed(), 0, "no replay recorded");

        // The replay step alone, outside run(): one payment, then the same bytes are refused.
        // (Exploit getters are external calls, so read them before vm.expectRevert.)
        address payee = e.PAYEE();
        bytes memory sig = e.SIG();
        token.mint(address(wallet), AMOUNT * 2);
        wallet.executeTransactionFromOutside(payee, AMOUNT, sig);
        assertEq(wallet.nonce(), 1, "nonce consumed");
        vm.expectRevert(bytes("sig"));
        wallet.executeTransactionFromOutside(payee, AMOUNT, sig);
        assertEq(token.balanceOf(payee), AMOUNT, "payee received the one authorized 1000");
        assertEq(token.balanceOf(address(wallet)), AMOUNT, "wallet keeps the other 1000");
    }

    /// The patched wallet still executes honest signed transfers: each fresh owner signature
    /// pays once and advances the nonce; a signature from another key is still rejected.
    function test_patched_signedTransferStillExecutes() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        Wallet wallet = e.wallet();
        token.mint(address(wallet), AMOUNT * 2);

        wallet.executeTransactionFromOutside(e.PAYEE(), AMOUNT, e.SIG());
        assertEq(token.balanceOf(e.PAYEE()), AMOUNT, "signed transfer paid");
        assertEq(wallet.nonce(), 1, "nonce advanced to 1");

        // A second patched wallet (domain 2) executes its own owner-signed nonce-0 transfer.
        Wallet wallet2 = new Wallet(address(token), 2);
        token.mint(address(wallet2), AMOUNT);
        wallet2.executeTransactionFromOutside(e.CONTROL_PAYEE(), AMOUNT, e.CONTROL_SIG());
        assertEq(token.balanceOf(e.CONTROL_PAYEE()), AMOUNT, "second wallet paid");
        assertEq(wallet2.nonce(), 1, "second wallet nonce advanced");

        // A signature over the current digest from a key that is not the owner is rejected.
        bytes32 next = keccak256(abi.encode(wallet.domain(), wallet.nonce(), e.PAYEE(), AMOUNT));
        (address other, uint256 otherKey) = makeAddrAndKey("other");
        assertTrue(other != SIGNER, "other key is not the owner");
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(otherKey, next);
        address payee = e.PAYEE();
        vm.expectRevert(bytes("sig"));
        wallet.executeTransactionFromOutside(payee, AMOUNT, abi.encodePacked(r, s, v));
        assertEq(wallet.nonce(), 1, "nonce unchanged by a rejected call");
        assertEq(token.balanceOf(address(wallet)), AMOUNT, "wallet keeps 1000");
    }
}
