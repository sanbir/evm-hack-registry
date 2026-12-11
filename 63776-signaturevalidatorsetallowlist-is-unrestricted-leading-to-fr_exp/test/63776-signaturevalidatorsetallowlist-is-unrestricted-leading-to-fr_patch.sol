// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SignatureValidator's setter becomes the
// internal _setAllowlist and TokenBank exposes setAllowlist only through a `restricted` wrapper, as
// Remora fixed it (commit cc447da). Everything else, including the Exploit, is the vulnerable file.
import "../patch/src/test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.sol";

/// @dev An honest single-signer allowlist, standing for Remora's real Allowlist contract.
contract SignerAllowlist {
    address public immutable remoraSigner;

    constructor(address remoraSigner_) {
        remoraSigner = remoraSigner_;
    }

    function isSigner(address signer) external view returns (bool) {
        return signer == remoraSigner;
    }
}

// Patch verification for finding 63776 (Cyfrin, Remora Dynamic Tokens v2.1).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr_exp.sol.
//
// Run offline: forge test --offline -vv
contract SetAllowlistPatchTest is Test {
    // Same value as TokenBank.REMORA_ADMIN in the patched file (the constant is internal there).
    address internal constant REMORA_ADMIN = 0x000000000000000000000000000000000000AD01;
    address internal constant INVESTOR = address(0xBEEF);
    address internal constant TOKEN_PLACEHOLDER = address(0xC2017A1);
    uint256 internal constant TOTAL_TOKENS = 10_000;
    bytes32 internal constant BUY_TOKEN_TYPEHASH =
        keccak256("BuyToken(address investor, address token, uint256 amount)");

    function _sign(uint256 key, address investor, uint256 amount) internal pure returns (bytes memory) {
        bytes32 structHash = keccak256(abi.encode(BUY_TOKEN_TYPEHASH, investor, TOKEN_PLACEHOLDER, amount));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched TokenBank: the Exploit's setAllowlist call reverts with
    /// AccessManagedUnauthorized, so no allowlist is installed and no token leaves the bank.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TokenBank bank = e.bank();
        MockCentralToken central = e.central();
        assertEq(central.balanceOf(address(bank)), TOTAL_TOKENS, "bank holds the inventory");

        vm.expectRevert(abi.encodeWithSelector(TokenBank.AccessManagedUnauthorized.selector, address(e)));
        e.run();

        assertEq(bank.allowlist(), address(0), "allowlist not replaced");
        assertEq(central.balanceOf(INVESTOR), 0, "investor got nothing");
        assertEq(central.balanceOf(address(bank)), TOTAL_TOKENS, "bank keeps its 10_000 tokens");
        assertEq(bank.purchased(INVESTOR), 0, "no purchase recorded");

        // Even with the allowlist unset, the attacker's self-signed coupon is rejected.
        address attackerSigner = e.SIGNER();
        bytes memory attackerSig = abi.encodePacked(e.R(), e.S(), e.V());
        vm.expectRevert(TokenBank.InvalidSignature.selector);
        bank.buyTokenOCP(attackerSigner, INVESTOR, TOKEN_PLACEHOLDER, TOTAL_TOKENS, attackerSig);
    }

    /// The Remora admin can still set the allowlist; a coupon signed by the real Remora signer
    /// then buys tokens off-chain-paid, while the attacker can neither swap the allowlist nor
    /// get a self-signed coupon accepted.
    function test_patched_adminSetsAllowlistAndSignedBuyWorks() public {
        Exploit e = new Exploit();
        TokenBank bank = e.bank();
        MockCentralToken central = e.central();

        (address remoraSigner, uint256 remoraKey) = makeAddrAndKey("REMORA_SIGNER");
        SignerAllowlist real = new SignerAllowlist(remoraSigner);

        // The zero-address check still applies to the admin.
        vm.prank(REMORA_ADMIN);
        vm.expectRevert(TokenBank.InvalidAddress.selector);
        bank.setAllowlist(address(0));

        vm.prank(REMORA_ADMIN);
        bank.setAllowlist(address(real));
        assertEq(bank.allowlist(), address(real), "admin installed the real allowlist");

        // An honest, Remora-signed purchase of 2_500 tokens goes through.
        bank.buyTokenOCP(remoraSigner, INVESTOR, TOKEN_PLACEHOLDER, 2_500, _sign(remoraKey, INVESTOR, 2_500));
        assertEq(central.balanceOf(INVESTOR), 2_500, "investor received 2_500");
        assertEq(central.balanceOf(address(bank)), 7_500, "bank inventory 7_500");
        assertEq(bank.purchased(INVESTOR), 2_500, "purchase recorded");

        // The attacker's coupon is rejected: its signer is not on the real allowlist.
        address attackerSigner = e.SIGNER();
        bytes memory attackerSig = abi.encodePacked(e.R(), e.S(), e.V());
        vm.expectRevert(TokenBank.InvalidSignature.selector);
        bank.buyTokenOCP(attackerSigner, INVESTOR, TOKEN_PLACEHOLDER, TOTAL_TOKENS, attackerSig);

        // And any other caller still cannot replace the allowlist.
        address rando = makeAddr("rando");
        MaliciousAllowlist mal = new MaliciousAllowlist(rando);
        vm.prank(rando);
        vm.expectRevert(abi.encodeWithSelector(TokenBank.AccessManagedUnauthorized.selector, rando));
        bank.setAllowlist(address(mal));
        assertEq(bank.allowlist(), address(real), "still the real allowlist");
        assertEq(central.balanceOf(address(bank)), 7_500, "inventory unchanged");
    }
}
