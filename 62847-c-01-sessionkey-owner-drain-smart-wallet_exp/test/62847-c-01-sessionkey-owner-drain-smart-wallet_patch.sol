// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CredibleAccountModule.validateApproval()
// accepts an approve only when the spender is the module itself, the check Etherspot shipped as
// _validateApproveCall() in commit c82e4a1. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol";

// Patch verification for finding 62847 (session key approves itself and drains the wallet).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62847-c-01-sessionkey-owner-drain-smart-wallet_exp.sol.
//
// Run offline: forge test --offline -vv
contract SessionKeyApprovePatchTest is Test {
    /// Same attack, patched module: the session's approve names the attacker as spender, so
    /// validation rejects it and the whole run() reverts before any token leaves the wallet.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        WalletToken token = exploit.token();
        SmartWallet wallet = exploit.wallet();

        vm.expectRevert(bytes("session call rejected"));
        exploit.run();

        // Nothing was approved or moved.
        assertEq(token.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(token.allowance(address(wallet), address(exploit)), 0, "no allowance to attacker");
        assertEq(exploit.drained(), 0, "drained stays 0");
    }

    /// Same call shape with any other non-module spender (here: this test contract) is rejected
    /// as well, and the wallet's balance stays intact.
    function test_patched_foreignSpenderRejected() public {
        WalletToken token = new WalletToken();
        CredibleAccountModule module = new CredibleAccountModule();
        SmartWallet wallet = new SmartWallet();
        token.mint(address(wallet), 1_000);

        assertFalse(module.validateApproval(address(this), 1_000), "foreign spender invalid");
        vm.expectRevert(bytes("session call rejected"));
        wallet.executeApprove(module, token, address(this), 1_000);

        vm.expectRevert(bytes("allowance"));
        token.transferFrom(address(wallet), address(this), 1_000);
        assertEq(token.balanceOf(address(wallet)), 1_000, "wallet keeps its tokens");
    }

    /// The honest flow still works: a session approve that names the module as spender passes
    /// validation and the wallet's allowance to the module is set, so the module can pull the
    /// session's tokens (as CredibleAccountModule.claim() does).
    function test_patched_approveModuleStillWorks() public {
        WalletToken token = new WalletToken();
        CredibleAccountModule module = new CredibleAccountModule();
        SmartWallet wallet = new SmartWallet();
        token.mint(address(wallet), 1_000);

        assertTrue(module.validateApproval(address(module), 100), "module spender valid");
        wallet.executeApprove(module, token, address(module), 100);
        assertEq(token.allowance(address(wallet), address(module)), 100, "module approved for 100");

        vm.prank(address(module));
        token.transferFrom(address(wallet), address(module), 100);
        assertEq(token.balanceOf(address(module)), 100, "module pulled the locked amount");
        assertEq(token.balanceOf(address(wallet)), 900, "wallet keeps the rest");
    }
}
