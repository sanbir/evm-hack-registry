// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): preCheck reverts
// with WalletMismatch unless the decoded sender is msg.sender, the check
// Shieldify recommended for H-03. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete.sol";

// Patch verification for finding 61413 (preCheck does not bind the wallet
// parameter to msg.sender). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61413PatchTest is Test {
    /// Same attack, patched module: preCheck reverts because wallet B named
    /// wallet A, so run() rolls back and B never receives the 1000 GLUE.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        WalletA walletA = e.walletA();
        CredibleAccountModule module = e.module();

        vm.expectRevert(
            abi.encodeWithSelector(CredibleAccountModule.WalletMismatch.selector, address(e), address(walletA))
        );
        e.run();

        // run() rolls back, including the mint and approve in the same call.
        assertEq(token.balanceOf(address(e)), 0, "B received nothing");
        assertEq(token.balanceOf(address(walletA)), 0, "mint rolled back with the revert");
        assertEq(module.locked(address(walletA)), 0, "A was not charged");
        assertEq(token.allowance(address(walletA), address(module)), 0, "approve rolled back");
    }

    /// An honest wallet can still charge its own balance through preCheck, and
    /// a different caller still cannot spend that wallet.
    function test_patched_walletCanChargeOwnBalance() public {
        Token token = new Token("Glue", "GLUE", 18);
        WalletA walletA = new WalletA();
        CredibleAccountModule module = new CredibleAccountModule(token);
        token.mint(address(walletA), 1000 ether);
        walletA.approve(token, address(module), 1000 ether);

        vm.prank(address(walletA));
        bytes memory hookData =
            module.preCheck(address(walletA), 0, abi.encode(address(walletA), uint256(1000 ether)));
        (address sender, uint256 cumulative) = abi.decode(hookData, (address, uint256));

        assertEq(sender, address(walletA), "hook names the caller");
        assertEq(cumulative, 1000 ether, "caller charged 1000 GLUE");
        assertEq(token.balanceOf(address(walletA)), 1000 ether, "transfer to self leaves A with 1000");
        assertEq(module.locked(address(walletA)), 1000 ether, "locked recorded for A");

        WalletA walletB = new WalletA();
        token.mint(address(walletB), 0);
        vm.prank(address(walletB));
        vm.expectRevert(
            abi.encodeWithSelector(
                CredibleAccountModule.WalletMismatch.selector, address(walletB), address(walletA)
            )
        );
        module.preCheck(address(walletB), 0, abi.encode(address(walletA), uint256(1000 ether)));
        assertEq(token.balanceOf(address(walletA)), 1000 ether, "A still holds 1000 after B's rejected call");
        assertEq(token.balanceOf(address(walletB)), 0, "B received nothing");
        assertEq(module.locked(address(walletA)), 1000 ether, "A's locked total unchanged");
    }
}
