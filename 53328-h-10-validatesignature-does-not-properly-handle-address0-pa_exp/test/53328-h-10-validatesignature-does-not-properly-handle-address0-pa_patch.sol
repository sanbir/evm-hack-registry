// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DynamicAccount
// ._validateSignature returns SIG_VALIDATION_FAILED when ECDSA.recover yields
// address(0), as Pashov H-10 recommends. Everything else is byte-for-byte the
// vulnerable file, including DynamicAccountFixed, the Exploit and the attack it runs.
import "../patch/src/test/53328-h-10-validatesignature-does-not-properly-handle-address0-pa.sol";

// Patch verification for finding 53328 (_validateSignature accepts address(0)).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53328-h-10-validatesignature-does-not-properly-handle-address0-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53328PatchTest is Test {
    /// Same attack, patched account: the zero signature recovers to address(0),
    /// validation fails, execute reverts with sig, and a pre-funded 1000 stays.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdc token = e.token();
        DynamicAccount account = e.account();

        // Fund first so a rolled-back run still has a balance to check.
        token.mint(address(account), 1000);
        assertEq(token.balanceOf(address(account)), 1000, "setup: account holds 1000");

        vm.expectRevert(bytes("sig"));
        e.run();

        assertEq(token.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(account)), 1000, "account keeps the 1000");
        assertEq(account.lastSigner(), address(0), "zero recovery never stored");

        bytes memory signature = e.zeroSignature();
        uint256 validation = account._validateSignature(
            keccak256(abi.encode(address(account), address(this), uint256(1000))),
            signature
        );
        assertEq(validation, 1, "SIG_VALIDATION_FAILED");
        assertEq(account.lastSigner(), address(0), "early return leaves lastSigner unset");
    }

    /// Recover still returns a real signer for a valid signature. That signer
    /// is not an admin and not agents(0), so execute still reverts and the
    /// 1000 stays. A zero signature is now rejected the same way.
    function test_patched_validSignatureStillRejectedWhenNotAgent() public {
        Usdc token = new Usdc();
        DynamicAccount account = new DynamicAccount(address(token));
        token.mint(address(account), 1000);

        uint256 pk = 0xA11CE;
        address signer = vm.addr(pk);
        bytes32 userOpHash = keccak256(abi.encode(address(account), address(this), uint256(1000)));
        bytes32 hash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", userOpHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, hash);
        bytes memory signature = abi.encodePacked(r, s, v);

        uint256 validation = account._validateSignature(userOpHash, signature);
        assertEq(account.lastSigner(), signer, "recover still returns the real signer");
        assertEq(validation, 1, "non-agent signer is still rejected");

        vm.expectRevert(bytes("sig"));
        account.execute(address(this), 1000, signature);
        assertEq(token.balanceOf(address(account)), 1000, "honest reject keeps the 1000");
        assertEq(token.balanceOf(address(this)), 0, "caller paid nothing");

        bytes memory zeroSig = abi.encodePacked(bytes32(0), bytes32(0), uint8(27));
        assertEq(account._validateSignature(userOpHash, zeroSig), 1, "zero signature rejected");
        vm.expectRevert(bytes("sig"));
        account.execute(address(this), 1000, zeroSig);
        assertEq(token.balanceOf(address(account)), 1000, "zero signature keeps the 1000");
    }
}
