// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenBank keeps a per-investor
// `nonces` mapping, signs it into the BuyToken hash and uses it up on every accepted
// signature, as Remora fixed finding #63777 (commit 4f73c1d). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe.sol";

// Patch verification for finding 63777 (buyTokenOCP signature reusable forever).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe_exp.sol.
//
// Run offline: forge test --offline -vv
contract SignatureReusePatchTest is Test {
    uint256 internal constant SIGNER_PK = 0xA11CE; // the Exploit's baked signer 0xe05f…cfF7
    address internal constant INVESTOR = address(0xBEEF);
    address internal constant TOKEN = address(0xC2017A1);
    uint256 internal constant INVENTORY = 5;

    /// Same Exploit, same calls, patched TokenBank. Its baked signature covers only
    /// (investor, token, amount); under the patched scheme the hash also carries the
    /// investor's nonce, so the signature does not recover to the signer and the first
    /// purchase already reverts. No token leaves the bank.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockCentralToken central = e.central();
        TokenBank bank = e.bank();
        assertEq(central.balanceOf(address(bank)), INVENTORY, "setup: inventory seeded");

        vm.expectRevert(TokenBank.InvalidSignature.selector);
        e.run();

        assertEq(central.balanceOf(INVESTOR), 0, "investor got no free tokens");
        assertEq(bank.purchased(INVESTOR), 0, "nothing purchased");
        assertEq(central.balanceOf(address(bank)), INVENTORY, "bank keeps its inventory");
        assertEq(bank.nonces(INVESTOR), 0, "nonce unchanged");
    }

    /// The replay itself, with a signature produced the patched way (nonce 0): the first
    /// purchase goes through and uses the nonce up; the same bytes submitted again revert,
    /// so one signature buys exactly one token.
    function test_patched_replayOfNoncedSignatureReverts() public {
        (MockCentralToken central, TokenBank bank, address signer) = _deploy();
        bytes memory sig = _sign(bank, INVESTOR, TOKEN, 1, 0);

        bank.buyTokenOCP(signer, INVESTOR, TOKEN, 1, sig);
        assertEq(central.balanceOf(INVESTOR), 1, "first purchase delivered");
        assertEq(bank.nonces(INVESTOR), 1, "nonce used up");

        for (uint256 i = 0; i < 4; i++) {
            vm.expectRevert(TokenBank.InvalidSignature.selector);
            bank.buyTokenOCP(signer, INVESTOR, TOKEN, 1, sig);
        }

        assertEq(central.balanceOf(INVESTOR), 1, "replays delivered nothing");
        assertEq(bank.purchased(INVESTOR), 1, "one purchase recorded");
        assertEq(central.balanceOf(address(bank)), INVENTORY - 1, "bank keeps the rest");
    }

    /// Honest flow: the signer issues one signature per purchase with the investor's current
    /// nonce; each is accepted once and the bank delivers every purchase.
    function test_patched_honestPurchasesWithFreshNonces() public {
        (MockCentralToken central, TokenBank bank, address signer) = _deploy();

        bank.buyTokenOCP(signer, INVESTOR, TOKEN, 2, _sign(bank, INVESTOR, TOKEN, 2, bank.nonces(INVESTOR)));
        bank.buyTokenOCP(signer, INVESTOR, TOKEN, 3, _sign(bank, INVESTOR, TOKEN, 3, bank.nonces(INVESTOR)));

        assertEq(central.balanceOf(INVESTOR), 5, "both purchases delivered");
        assertEq(bank.purchased(INVESTOR), 5, "purchases recorded");
        assertEq(bank.nonces(INVESTOR), 2, "one nonce per purchase");
        assertEq(central.balanceOf(address(bank)), 0, "inventory sold");

        // A signature from a key that is not an authorized signer is still rejected.
        central.mint(address(bank), 1);
        uint256 nonce = bank.nonces(INVESTOR);
        bytes32 digest = _digest(INVESTOR, TOKEN, 1, nonce);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xB0B, digest);
        vm.expectRevert(TokenBank.InvalidSignature.selector);
        bank.buyTokenOCP(signer, INVESTOR, TOKEN, 1, abi.encodePacked(r, s, v));
    }

    function _deploy() internal returns (MockCentralToken central, TokenBank bank, address signer) {
        central = new MockCentralToken();
        SimpleAllowlist allow = new SimpleAllowlist();
        bank = new TokenBank(central, address(allow));
        signer = vm.addr(SIGNER_PK);
        assertEq(signer, 0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7, "same signer as the Exploit");
        allow.addSigner(signer);
        central.mint(address(bank), INVENTORY);
    }

    function _digest(address investor, address token, uint256 amount, uint256 nonce) internal pure returns (bytes32) {
        bytes32 typehash = keccak256("BuyToken(address investor, address token, uint256 amount, uint256 nonce)");
        bytes32 structHash = keccak256(abi.encode(typehash, investor, token, amount, nonce));
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", structHash));
    }

    function _sign(TokenBank bank, address investor, address token, uint256 amount, uint256 nonce)
        internal
        view
        returns (bytes memory)
    {
        assertEq(bank.BUY_TOKEN_TYPEHASH(), keccak256("BuyToken(address investor, address token, uint256 amount, uint256 nonce)"));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, _digest(investor, token, amount, nonce));
        return abi.encodePacked(r, s, v);
    }
}
