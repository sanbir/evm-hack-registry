// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CredibleAccountModule.validateUserOp
// reverts CredibleAccountModule_ModuleNotInstalled unless validatorInitialized[msg.sender],
// and reverts CredibleAccountModule_InvalidCaller unless msg.sender == wallet, matching the
// checks Etherspot shipped in commit bbbbf946. Everything else is byte-for-byte the
// vulnerable file, including the Exploit, CredibleAccountModuleFixed, and the attack it runs.
import "../patch/src/test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is.sol";

// Patch verification for finding 61412 (CredibleAccountModule.validateUserOp does not
// authenticate the caller). The control (the attack succeeds on the original code) is
// the PoC's own test, test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is_exp.sol.
//
// Run offline: cd 61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is_exp && forge test --offline -vv
contract Finding61412PatchTest is Test {
    /// Same setup and the same outsider userOp, patched module: the call reverts and
    /// the wallet keeps its 1000 GLUE.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Wallet wallet = e.wallet();
        CredibleAccountModule module = e.module();
        uint256 n = e.N();

        token.mint(address(wallet), n);
        wallet.approve(token, address(module), n);
        wallet.install(address(module));
        module.bind(e.sessionKey(), address(wallet));
        bytes memory signature = abi.encodePacked(bytes20(uint160(e.sessionKey())), new bytes(45));

        vm.prank(address(e));
        vm.expectRevert(
            abi.encodeWithSelector(CredibleAccountModule.CredibleAccountModule_ModuleNotInstalled.selector, address(e))
        );
        module.validateUserOp(address(wallet), n, signature);

        assertEq(token.balanceOf(address(wallet)), n, "wallet keeps 1000 GLUE");
        assertEq(token.balanceOf(address(e)), 0, "outsider received nothing");
        assertTrue(module.validatorInitialized(address(wallet)), "wallet remains installed");
        assertFalse(module.validatorInitialized(address(e)), "caller was never installed");
    }

    /// The same Exploit.run() against the patched module also reverts, so the original
    /// attack path cannot empty the wallet.
    function test_patched_exploitRunReverts() public {
        Exploit e = new Exploit();
        vm.expectRevert(
            abi.encodeWithSelector(CredibleAccountModule.CredibleAccountModule_ModuleNotInstalled.selector, address(e))
        );
        e.run();
        assertEq(e.token().balanceOf(address(e)), 0, "outsider received nothing");
    }

    /// An outsider who self-installs still cannot move the wallet's 1000 GLUE:
    /// validateUserOp binds the caller to the wallet argument.
    function test_patched_installedOutsiderCannotMoveWalletGlue() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Wallet wallet = e.wallet();
        CredibleAccountModule module = e.module();
        uint256 n = e.N();

        token.mint(address(wallet), n);
        wallet.approve(token, address(module), n);
        wallet.install(address(module));
        module.bind(e.sessionKey(), address(wallet));
        bytes memory signature = abi.encodePacked(bytes20(uint160(e.sessionKey())), new bytes(45));

        vm.prank(address(e));
        module.onInstall();
        assertTrue(module.validatorInitialized(address(e)), "outsider self-installed");

        vm.prank(address(e));
        vm.expectRevert(CredibleAccountModule.CredibleAccountModule_InvalidCaller.selector);
        module.validateUserOp(address(wallet), n, signature);

        assertEq(token.balanceOf(address(wallet)), n, "wallet keeps 1000 GLUE");
        assertEq(token.balanceOf(address(e)), 0, "outsider received nothing");
        assertTrue(module.validatorInitialized(address(wallet)), "wallet remains installed");
    }

    /// An installed wallet can still validate a matching userOp: the call returns 0
    /// and the session is marked spent. A short signature still returns 1.
    function test_patched_installedWalletCanValidate() public {
        Token token = new Token("Glue", "GLUE", 18);
        Wallet wallet = new Wallet();
        CredibleAccountModule module = new CredibleAccountModule(token);
        token.mint(address(wallet), 1000 ether);
        wallet.approve(token, address(module), 1000 ether);
        wallet.install(address(module));
        address sessionKey = address(0xBEEF);
        module.bind(sessionKey, address(wallet));
        bytes memory signature = abi.encodePacked(bytes20(uint160(sessionKey)), new bytes(45));

        vm.prank(address(wallet));
        uint256 shortCode = module.validateUserOp(address(wallet), 1000 ether, new bytes(10));
        assertEq(shortCode, 1, "short signature still rejected");
        assertEq(token.balanceOf(address(wallet)), 1000 ether, "short signature moves nothing");

        vm.prank(address(wallet));
        uint256 code = module.validateUserOp(address(wallet), 1000 ether, signature);
        assertEq(code, 0, "installed wallet validates");
        assertEq(token.balanceOf(address(wallet)), 1000 ether, "self transferFrom leaves N in the wallet");
        assertFalse(module.live(sessionKey), "session marked spent");
        assertTrue(module.validatorInitialized(address(wallet)), "wallet remains installed");
    }
}
