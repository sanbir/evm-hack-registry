// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoVault.topOff keys
// userToAccount on record.owner, as Pashov C-04 recommends. Everything else is
// byte-for-byte the vulnerable file, including OmoVaultFixed, the Exploit, and
// the run it performs.
import "../patch/src/test/53315-c-04-funds-get-locked-in-the-vault-pashov-audit-group-none-o.sol";

// Patch verification for finding 53315 (OmoVault.topOff keys the agent check on
// record.receiver). The control (the redeem locks on the original code) is the
// PoC's own test, test/53315-c-04-funds-get-locked-in-the-vault-pashov-audit-group-none-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53315PatchTest is Test {
    /// Same attack, patched vault: topOff pays the named receiver, so the exploit's
    /// require that topOff reverted fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken asset = e.asset();
        OmoVault vault = e.vault();
        Receiver receiver = e.receiver();
        Owner owner = e.owner();
        OmoAgent account = e.account();

        vm.expectRevert(bytes("topOff did not revert"));
        e.run();

        // The run was rolled back: nothing minted, nothing locked in the vault.
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty after revert");
        assertEq(asset.balanceOf(address(receiver)), 0, "receiver empty after revert");
        assertEq(asset.balanceOf(address(owner)), 0, "owner empty after revert");
        assertFalse(e.topOffReverted(), "flag unset");
        assertEq(e.stuck(), 0, "stuck unset");
        assertEq(e.paidOut(), 0, "paidOut unset");

        // Same vault and accounts the exploit built: a redeem to the other
        // receiver now pays 1000 and empties the vault.
        asset.mint(address(owner), 1000);
        owner.fund(IRedeem(address(vault)), address(receiver), 1000);
        vm.prank(address(e));
        vault.topOff();

        assertEq(asset.balanceOf(address(receiver)), 1000, "receiver paid 1000");
        assertEq(asset.balanceOf(address(vault)), 0, "vault emptied");
        assertEq(vault.paid(), 1000, "paid recorded");
        assertEq(vault.userToAccount(address(owner)), address(account), "owner registered");
        assertEq(vault.userToAccount(address(receiver)), address(0), "receiver still unregistered");
    }

    /// The patched vault still pays a redeem whose receiver is the owner, and an
    /// unauthorized caller still cannot finish topOff.
    function test_patched_redeemToOtherReceiverPays() public {
        MiniToken asset = new MiniToken("OUSD");
        address agentCaller = address(0xA11CE);
        OmoAgent account = new OmoAgent(agentCaller);
        OmoVault vault = new OmoVault(address(asset));
        Owner owner = new Owner(address(asset));
        Receiver receiver = new Receiver();
        vault.register(address(owner), address(account));

        asset.mint(address(owner), 1000);
        owner.fund(IRedeem(address(vault)), address(receiver), 1000);

        vm.expectRevert(bytes("UNAUTHORIZED_AGENT"));
        vault.topOff();
        assertEq(asset.balanceOf(address(vault)), 1000, "unauthorized call leaves the deposit");

        vm.prank(agentCaller);
        vault.topOff();

        assertEq(asset.balanceOf(address(receiver)), 1000, "other receiver paid");
        assertEq(asset.balanceOf(address(vault)), 0, "vault emptied");
        assertEq(vault.paid(), 1000, "paid recorded");
        (, , uint256 pendingAssets) = vault.pending();
        assertEq(pendingAssets, 0, "pending cleared");

        // A second redeem that pays the owner still works.
        asset.mint(address(owner), 400);
        owner.fund(IRedeem(address(vault)), address(owner), 400);
        vm.prank(agentCaller);
        vault.topOff();
        assertEq(asset.balanceOf(address(owner)), 400, "self redeem paid");
        assertEq(asset.balanceOf(address(vault)), 0, "vault emptied again");
        assertEq(vault.paid(), 400, "paid updated");
    }
}
