// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _createRedeemRequest writes
// lastRedeemRequestId on the receiver, the address whose redeem bucket it just credited,
// as Amphor shipped in PR #103. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to.sol";

// Patch verification for finding 30917 (delegated requestRedeem locks the assets).
// The control (the assets are locked on the original code) is the PoC's own test,
// test/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30917PatchTest is Test {
    /// Same run, patched vault: the delegate's claim finds its epoch-1 request and is paid
    /// 20 assets, so the exploit's check that the delegate got nothing reverts and the
    /// whole run (deposit included) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        AsyncSynthVault vault = e.vault();

        vm.expectRevert(bytes("delegate claimed assets"));
        e.run();

        assertEq(asset.balanceOf(address(vault.claimableSilo())), 0, "nothing locked in the silo");
        assertEq(e.lockedAssets(), 0, "no locked assets recorded");
        assertEq(vault.epochId(), 1, "run rolled back");

        // The same steps outside the require-checked run: the 20 assets reach the receiver.
        Shareholder shareOwner = e.shareOwner();
        Delegate delegate = e.delegate();
        asset.mint(address(shareOwner), 20 ether);
        shareOwner.depositAll();
        shareOwner.approveDelegate(address(delegate));
        vm.prank(address(e)); // the Exploit deployed the vault, so it is vaultOwner
        vault.close();
        delegate.request(vault, 20 ether, address(delegate), address(shareOwner));
        assertEq(vault.lastRedeemRequestId(address(delegate)), 1, "id written on the receiver");
        assertEq(vault.lastRedeemRequestId(address(shareOwner)), 0, "owner not tagged");
        vm.prank(address(e));
        vault.settle();

        uint256 delegatePaid = delegate.claim(vault);
        uint256 ownerPaid = shareOwner.claim();
        assertEq(delegatePaid, 20 ether, "receiver paid 20");
        assertEq(ownerPaid, 0, "owner is not the claimant");
        assertEq(asset.balanceOf(address(delegate)), 20 ether, "delegate holds the 20 assets");
        assertEq(asset.balanceOf(address(vault.claimableSilo())), 0, "silo emptied");
        assertEq(vault.redeemRequestBalanceOf(1, address(delegate)), 0, "bucket consumed");
        console2.log("patched delegate payout", delegatePaid);
        console2.log("patched silo balance", asset.balanceOf(address(vault.claimableSilo())));
    }

    /// An owner redeeming for itself still works: the id lands on the owner (= receiver),
    /// the claim pays 20, and a second request in the same epoch adds to the same bucket.
    function test_patched_selfRedeemStillPays() public {
        Asset asset = new Asset();
        AsyncSynthVault vault = new AsyncSynthVault(asset);
        Shareholder holder = new Shareholder(asset, vault);
        asset.mint(address(holder), 20 ether);
        holder.depositAll();
        vault.close();

        // Two requests in epoch 1, filed through the holder's own address.
        vm.startPrank(address(holder));
        vault.requestRedeem(5 ether, address(holder), address(holder), "");
        vault.requestRedeem(15 ether, address(holder), address(holder), "");
        vm.stopPrank();
        assertEq(vault.lastRedeemRequestId(address(holder)), 1, "id on owner = receiver");
        assertEq(vault.redeemRequestBalanceOf(1, address(holder)), 20 ether, "bucket accumulates");
        assertEq(vault.previewClaimRedeem(address(holder)), 0, "not claimable before settle");

        vault.settle();
        assertEq(vault.epochId(), 2, "epoch advanced");
        assertEq(vault.previewClaimRedeem(address(holder)), 20 ether, "claimable after settle");

        uint256 paid = holder.claim();
        assertEq(paid, 20 ether, "holder paid 20");
        assertEq(asset.balanceOf(address(holder)), 20 ether, "assets back");
        assertEq(asset.balanceOf(address(vault.claimableSilo())), 0, "silo emptied");
        assertEq(vault.previewClaimRedeem(address(holder)), 0, "nothing left to claim");
    }
}
