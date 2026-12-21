// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): onInstall as a hook
// reverts with CredibleAccountModule_InvalidCaller unless msg.sender is the
// multiplexer, the check Etherspot shipped in commit a233fcf. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack
// it runs, and the existing CredibleAccountModuleFixed control contract.
import "../patch/src/test/61414-h-04-modularetherspotwallet-can-get-dosed-from-uninstalling.sol";

// Patch verification for finding 61414 (hook install DoSes uninstall / execute).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61414-h-04-modularetherspotwallet-can-get-dosed-from-uninstalling_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61414PatchTest is Test {
    /// Same attack, patched module: the hook install is not from the multiplexer,
    /// so onInstall reverts and the whole run rolls back. The wallet is not stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Wallet wallet = e.wallet();
        CredibleAccountModule module = e.module();

        assertEq(token.balanceOf(address(wallet)), 0, "setup: wallet empty");
        assertFalse(module.validatorInitialized(address(wallet)), "setup: validator off");
        assertFalse(module.hookInitialized(address(wallet)), "setup: hook off");

        vm.expectRevert(CredibleAccountModule.CredibleAccountModule_InvalidCaller.selector);
        e.run();

        // Mint and module writes were inside run(), so the revert leaves the wallet empty
        // and neither flag set. The original run left 1000 GLUE stuck with both flags true.
        assertEq(token.balanceOf(address(wallet)), 0, "wallet was not funded");
        assertEq(token.balanceOf(address(e)), 0, "caller received nothing");
        assertFalse(module.validatorInitialized(address(wallet)), "validator install rolled back");
        assertFalse(module.hookInitialized(address(wallet)), "hook was not installed");
        assertEq(module.activeHook(address(wallet)), address(0), "active hook unchanged");
    }

    /// Honest users can still install the validator, uninstall it, and execute.
    /// A hook install from the multiplexer still works; a hook install from anyone
    /// else reverts and does not freeze the wallet.
    function test_patched_uninstallAndExecuteStillWork() public {
        Token token = new Token("Glue", "GLUE", 18);
        Multiplexer multiplexer = new Multiplexer();
        CredibleAccountModule module = new CredibleAccountModule(address(multiplexer));
        Wallet wallet = new Wallet(token, address(module));
        token.mint(address(wallet), 1000 ether);
        module.setMultiplexer(address(wallet));
        module.onInstall(address(wallet), 1);
        assertTrue(module.validatorInitialized(address(wallet)), "validator installed");

        vm.expectRevert(CredibleAccountModule.CredibleAccountModule_InvalidCaller.selector);
        module.onInstall(address(wallet), 2);
        assertFalse(module.hookInitialized(address(wallet)), "hook install rejected");

        module.onUninstall(address(wallet), 1);
        assertFalse(module.validatorInitialized(address(wallet)), "validator uninstalled");

        bool paid = wallet.execute(address(this), 1000 ether);
        assertTrue(paid, "execute works");
        assertEq(token.balanceOf(address(this)), 1000 ether, "caller received N");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet paid N");

        vm.prank(address(multiplexer));
        module.onInstall(address(wallet), 2);
        assertTrue(module.hookInitialized(address(wallet)), "multiplexer installed the hook");
        assertEq(module.activeHook(address(wallet)), address(module), "module is the active hook");
    }
}
