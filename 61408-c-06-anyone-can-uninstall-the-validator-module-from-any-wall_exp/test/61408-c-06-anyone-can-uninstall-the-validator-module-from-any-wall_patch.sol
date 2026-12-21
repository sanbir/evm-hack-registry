// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): onUninstall reverts
// with CredibleAccountModule_SenderMismatch unless the calldata sender is
// msg.sender or the caller is the HookMultiPlexer, the check Etherspot shipped
// in commit bbbbf94. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/61408-c-06-anyone-can-uninstall-the-validator-module-from-any-wall.sol";

// Patch verification for finding 61408 (anyone can uninstall the validator module).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61408-c-06-anyone-can-uninstall-the-validator-module-from-any-wall_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61408PatchTest is Test {
    /// Same attack, patched module: onUninstall reverts because the exploit is
    /// neither the named wallet nor the multiplexer, so the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdc token = e.token();
        VictimWallet wallet = e.wallet();
        CredibleAccountModule module = e.module();
        Owner owner = e.owner();

        assertEq(token.balanceOf(address(e)), 1_000_000_000, "setup: exploit holds 1000 USDC");
        assertEq(token.balanceOf(address(wallet)), 0, "setup: wallet empty");
        assertFalse(module.isInitialized(address(wallet)), "setup: validator not installed");

        vm.expectRevert(
            abi.encodeWithSelector(
                CredibleAccountModule.CredibleAccountModule_SenderMismatch.selector,
                address(wallet),
                address(e)
            )
        );
        e.run();

        assertEq(token.balanceOf(address(e)), 1_000_000_000, "exploit still holds the 1000 USDC");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet was not funded");
        assertEq(token.balanceOf(address(owner)), 0, "owner received nothing");
        assertFalse(module.isInitialized(address(wallet)), "install rolled back with the revert");
        assertEq(module.uninstalledFrom(), address(0), "no uninstall recorded");
        assertEq(wallet.executions(), 0, "no execute recorded");
    }

    /// Honest users still install, execute, withdraw, and uninstall from the wallet.
    function test_patched_ownerCanInstallExecuteAndWalletCanUninstall() public {
        Usdc token = new Usdc();
        HookMultiPlexer mux = new HookMultiPlexer();
        CredibleAccountModule module = new CredibleAccountModule(address(mux));
        Owner owner = new Owner();
        VictimWallet wallet = new VictimWallet(module, address(owner), token, address(mux));
        token.mint(address(wallet), 1_000_000_000);

        owner.install(wallet);
        assertTrue(module.isInitialized(address(wallet)), "installed");

        owner.execute(wallet, address(owner), 0);
        assertEq(wallet.executions(), 1, "zero-amount execute ran");

        // An outside caller still cannot uninstall another wallet's validator.
        vm.expectRevert(
            abi.encodeWithSelector(
                CredibleAccountModule.CredibleAccountModule_SenderMismatch.selector,
                address(wallet),
                address(this)
            )
        );
        module.onUninstall(abi.encode(uint256(1), address(wallet)));
        assertTrue(module.isInitialized(address(wallet)), "validator stayed installed");

        owner.execute(wallet, address(owner), 1_000_000_000);
        assertEq(token.balanceOf(address(owner)), 1_000_000_000, "owner withdrew 1000 USDC");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet emptied");
        assertEq(wallet.executions(), 2, "withdraw execute ran");

        vm.prank(address(wallet));
        module.onUninstall(abi.encode(uint256(1), address(wallet)));
        assertFalse(module.isInitialized(address(wallet)), "wallet uninstalled its own validator");
        assertEq(module.uninstalledFrom(), address(wallet), "uninstall recorded the wallet");
    }
}
