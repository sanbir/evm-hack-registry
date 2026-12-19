// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _typedDataSignFields
// sets verifyingContract to msg.sender, the account bind Cantina recommended and
// Rhinestone shipped in PR 77 via the caller's EIP-712 domain. SmartSessionFixed
// is unchanged. The Exploit still deploys SmartSession and runs the same replay.
import {
    Account as SessionAccount,
    Exploit,
    SmartSession,
    Usdc
} from "../patch/src/test/42064-erc-7739-does-not-use-correct-verifyingcontract-address-cant.sol";

// Patch verification for finding 42064 (ERC-7739 verifyingContract is the module).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42064-erc-7739-does-not-use-correct-verifyingcontract-address-cant_exp.sol.
//
// Run offline: forge test --offline -vv
contract Erc7739VerifyingContractPatchTest is Test {
    uint256 internal constant PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function _signDigest(bytes32 digest) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PK, digest);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched SmartSession: the module-bound signature is rejected
    /// on the first accept, so account B is never asked to pay.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        bytes32 moduleDigest = e.session().digestFor(address(e.session()), e.RECIPIENT(), e.AMOUNT());
        e.setReplaySig(_signDigest(moduleDigest));

        vm.expectRevert(bytes("account A rejected its signature"));
        e.run();

        assertEq(e.token().balanceOf(e.RECIPIENT()), 0, "recipient got nothing");
        assertEq(e.token().balanceOf(address(e.accountA())), 1_000_000_000, "A kept 1000");
        assertEq(e.token().balanceOf(address(e.accountB())), 1_000_000_000, "B kept 1000");
    }

    /// An account can still pay with a signature bound to itself. The same bytes
    /// do not authorize a second account that shares the signer.
    function test_patched_accountBoundSignatureStillPays() public {
        Usdc token = new Usdc();
        SmartSession session = new SmartSession();
        SessionAccount a = new SessionAccount(session, token);
        SessionAccount b = new SessionAccount(session, token);
        token.mint(address(a), 1_000_000_000);
        token.mint(address(b), 1_000_000_000);

        address recipient = 0x3333333333333333333333333333333333333333;
        bytes memory sigA = _signDigest(session.digestFor(address(a), recipient, 1_000_000_000));

        a.execute(recipient, 1_000_000_000, sigA);
        assertEq(token.balanceOf(recipient), 1_000_000_000, "A paid 1000");
        assertEq(token.balanceOf(address(a)), 0, "A spent its balance");

        vm.expectRevert(bytes("sig"));
        b.execute(recipient, 1_000_000_000, sigA);
        assertEq(token.balanceOf(address(b)), 1_000_000_000, "B kept 1000");
        assertEq(token.balanceOf(recipient), 1_000_000_000, "replay paid nothing extra");

        bytes memory sigB = _signDigest(session.digestFor(address(b), recipient, 1_000_000_000));
        b.execute(recipient, 1_000_000_000, sigB);
        assertEq(token.balanceOf(recipient), 2_000_000_000, "B paid with its own signature");
        assertEq(token.balanceOf(address(b)), 0, "B spent its balance");
    }
}
