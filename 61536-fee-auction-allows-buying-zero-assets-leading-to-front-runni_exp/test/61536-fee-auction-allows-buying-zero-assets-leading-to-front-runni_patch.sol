// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeAuction._transferOutAssets
// reverts when the summed balances are zero, the short-term check Trail of Bits
// recommended for TOB-CAP-13. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/61536-fee-auction-allows-buying-zero-assets-leading-to-front-runni.sol";

// Patch verification for finding 61536 (FeeAuction buy of an empty basket still takes payment).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61536-fee-auction-allows-buying-zero-assets-leading-to-front-runni_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61536PatchTest is Test {
    /// Same attack, patched auction: the second buy finds an empty basket and reverts,
    /// so the whole run is rolled back. The victim keeps 200 and the auction keeps 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("zero assets"));
        e.run();

        assertEq(e.asset().balanceOf(address(e.auction())), 1000 ether, "auction still holds the basket");
        assertEq(e.asset().balanceOf(address(e)), 0, "searcher received nothing");
        assertEq(e.asset().balanceOf(address(e.victim())), 0, "victim assets");
        assertEq(e.pay().balanceOf(address(e.victim())), 200 ether, "victim kept the 200");
        assertEq(e.pay().balanceOf(address(e)), 100 ether, "searcher payment not taken");
        assertEq(e.pay().balanceOf(address(e.treasury())), 0, "treasury received nothing");
        assertEq(e.auction().zeroAssetPaid(), 0, "no empty-basket payment recorded");
        assertEq(e.auction().startPrice(), 100 ether, "start price unchanged");
    }

    /// An honest buyer still receives the basket and pays the start price. A later buy
    /// of the emptied auction reverts and does not take a second payment.
    function test_patched_honestBuyTakesTheBasket() public {
        MockToken pay = new MockToken();
        MockToken asset = new MockToken();
        Treasury treasury = new Treasury();
        FeeAuction auction = new FeeAuction(pay, address(treasury), 100 ether);
        asset.mint(address(auction), 1000 ether);
        pay.mint(address(this), 300 ether);
        pay.approve(address(auction), type(uint256).max);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        auction.buy(assets, address(this));

        assertEq(asset.balanceOf(address(this)), 1000 ether, "buyer received the basket");
        assertEq(pay.balanceOf(address(this)), 200 ether, "paid the 100 start price");
        assertEq(pay.balanceOf(address(treasury)), 100 ether, "treasury received 100");
        assertEq(auction.startPrice(), 200 ether, "next start price doubled");
        assertEq(asset.balanceOf(address(auction)), 0, "auction emptied");

        vm.expectRevert(bytes("zero assets"));
        auction.buy(assets, address(this));
        assertEq(pay.balanceOf(address(this)), 200 ether, "second payment was not taken");
        assertEq(asset.balanceOf(address(this)), 1000 ether, "buyer still holds the basket");
        assertEq(auction.zeroAssetPaid(), 0, "empty buy was not recorded");
    }
}
