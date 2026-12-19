// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched Authenticator: authenticate reverts with InvalidSignature when
// ecrecover returns address(0). AuthenticatorFixed and Exploit are unchanged.
import {
    Authenticator,
    Exploit,
    TermAuth,
    Token,
    Vault
} from "../patch/src/test/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s.sol";

// Patch verification for finding 26297 (ecrecover(address(0)) accepted as the user).
// The control (the zero signature drains the vault on the original code) is the PoC's
// own test, test/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26297PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant AMOUNT = 1_000 ether;

    function _sign(uint256 pk, uint256 nonce, address user) internal pure returns (bytes memory) {
        string memory header = "\x19Ethereum Signed Message:\n32";
        bytes32 check = keccak256(abi.encodePacked(header, keccak256(abi.encodePacked(nonce, user))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, check);
        return abi.encodePacked(r, s, v);
    }

    /// Same zero-signature withdraw, patched authenticator: InvalidSignature, no transfer.
    function test_patched_exploitBlocked() public {
        Token token = new Token();
        Authenticator auth = new Authenticator();
        Vault vault = new Vault(token, auth);
        token.mint(address(vault), AMOUNT);

        bytes memory sig = new bytes(65);
        TermAuth memory termAuth = TermAuth({user: address(0), nonce: 1, signature: sig});

        vm.expectRevert(Authenticator.InvalidSignature.selector);
        vault.withdraw(termAuth, ATTACKER, AMOUNT);

        assertEq(token.balanceOf(address(vault)), AMOUNT, "vault keeps 1000");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker received nothing");
        assertFalse(auth.usedNonces(1), "reverted auth did not consume the nonce");

        Exploit e = new Exploit();
        vm.expectRevert(Authenticator.InvalidSignature.selector);
        e.run();

        assertEq(e.taken(), 0, "exploit recorded nothing");
        assertEq(address(e.token()), address(0), "exploit deploy rolled back");
        assertEq(address(e.vault()), address(0), "vault deploy rolled back");
        emit log_named_uint("vault balance after zero signature", token.balanceOf(address(vault)));
        emit log_named_uint("attacker balance after zero signature", token.balanceOf(ATTACKER));
    }

    /// A real signature still withdraws, a replay is rejected, and a mismatched user pays nothing.
    function test_patched_signedWithdrawPaysTheSigner() public {
        uint256 pk = 0xA11CE;
        address user = vm.addr(pk);
        Token token = new Token();
        Authenticator auth = new Authenticator();
        Vault vault = new Vault(token, auth);
        token.mint(address(vault), AMOUNT);

        TermAuth memory termAuth = TermAuth({user: user, nonce: 1, signature: _sign(pk, 1, user)});
        vault.withdraw(termAuth, user, AMOUNT);

        assertEq(token.balanceOf(user), AMOUNT, "signer received 1000");
        assertEq(token.balanceOf(address(vault)), 0, "vault paid the signer");
        assertTrue(auth.usedNonces(1), "nonce consumed");

        token.mint(address(vault), 500 ether);
        vm.expectRevert(abi.encodeWithSelector(Authenticator.NonceAlreadyUsed.selector, uint256(1)));
        vault.withdraw(termAuth, user, 500 ether);
        assertEq(token.balanceOf(address(vault)), 500 ether, "replay moved nothing");
        assertEq(token.balanceOf(user), AMOUNT, "signer did not receive the replay");

        address other = vm.addr(0xB0B);
        TermAuth memory mismatched = TermAuth({user: other, nonce: 2, signature: _sign(pk, 2, other)});
        vm.expectRevert(bytes("auth"));
        vault.withdraw(mismatched, other, 500 ether);
        assertEq(token.balanceOf(address(vault)), 500 ether, "mismatched user moved nothing");
        assertEq(token.balanceOf(other), 0, "other received nothing");
        assertFalse(auth.usedNonces(2), "failed auth did not consume nonce 2");
        emit log_named_uint("signer balance after valid withdraw", token.balanceOf(user));
        emit log_named_uint("vault balance after replay and mismatch", token.balanceOf(address(vault)));
    }
}
