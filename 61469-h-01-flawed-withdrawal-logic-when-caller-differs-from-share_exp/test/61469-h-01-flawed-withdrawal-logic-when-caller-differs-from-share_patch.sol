// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HyperEvmVault._withdraw
// requires caller == owner, the check Blueberry shipped in PR #23. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    HyperEvmVault,
    MiniToken,
    Actor
} from "../patch/src/test/61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share.sol";

// Patch verification for finding 61469 (H-01): previewWithdraw/previewRedeem convert
// on msg.sender, so an approved spender could redeem the owner's shares at the
// caller's snapshot. The control (the attack succeeds on the original code) is the
// PoC's own test, test/61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61469PatchTest is Test {
    /// Same attack, patched vault: the spender redeem reverts, so the 200e18 theft
    /// never happens. run() is one call, so the reverted setup leaves constructor state.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken asset = e.asset();
        HyperEvmVault vault = e.vault();
        Actor owner = e.owner();

        vm.expectRevert(bytes("OnlyOwnerCanWithdraw"));
        e.run();

        assertEq(asset.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(asset.balanceOf(address(vault)), 0, "vault paid out nothing");
        assertEq(vault.balanceOf(address(owner)), 0, "owner shares unchanged from constructor");
        assertEq(e.assetsReceived(), 0, "redeem never recorded a payout");
        assertEq(e.netTheft(), 0, "no theft recorded");
    }

    /// Honest path: the share owner redeems their own request and is paid that
    /// request's assets. An approved spender still cannot redeem those shares.
    function test_patched_ownerRedeemPaysOwnRequest() public {
        MiniToken asset = new MiniToken();
        HyperEvmVault vault = new HyperEvmVault(asset);
        Actor user = new Actor();
        Actor spender = new Actor();

        asset.mint(address(user), 100e18);
        user.deposit(vault, asset, 100e18);
        vault.setRedeemPrice(1e18);
        user.requestRedeem(vault, 100e18);

        // Spender needs its own request so previewRedeem does not divide by zero
        // before _withdraw; the protocol's OnlyOwnerCanWithdraw test does the same.
        asset.mint(address(spender), 100e18);
        spender.deposit(vault, asset, 100e18);
        spender.requestRedeem(vault, 100e18);

        (uint256 reqShares, uint256 reqAssets) = vault.redeemRequestOf(address(user));
        assertEq(reqShares, 100e18, "owner request shares");
        assertEq(reqAssets, 100e18, "owner request assets");
        vm.prank(address(user));
        assertEq(vault.previewRedeem(100e18), 100e18, "preview uses the owner's snapshot when owner calls");

        user.approveShares(vault, address(spender), 100e18);
        vm.prank(address(spender));
        vm.expectRevert(bytes("OnlyOwnerCanWithdraw"));
        vault.redeem(100e18, address(spender), address(user));

        assertEq(vault.balanceOf(address(user)), 100e18, "spender redeem burned nothing");
        assertEq(asset.balanceOf(address(vault)), 200e18, "vault still holds both deposits");
        assertEq(asset.balanceOf(address(spender)), 0, "spender received nothing");

        vm.prank(address(user));
        uint256 assets = vault.redeem(100e18, address(user), address(user));
        assertEq(assets, 100e18, "owner paid own request assets");
        assertEq(asset.balanceOf(address(user)), 100e18, "owner received 100e18");
        assertEq(vault.balanceOf(address(user)), 0, "owner shares burned");
        assertEq(asset.balanceOf(address(vault)), 100e18, "vault paid the owner and kept the spender deposit");
    }
}
