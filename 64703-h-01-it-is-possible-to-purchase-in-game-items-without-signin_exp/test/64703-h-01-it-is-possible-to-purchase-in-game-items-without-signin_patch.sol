// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Shop.purchaseShopItem
// starts with require(hasSignedUp[msg.sender], "Has not signed up yet"), the check
// Shieldify recommended for finding H-01. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Credit,
    Shop,
    Exploit
} from "../patch/src/test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin.sol";

// Patch verification for finding 64703 (Ruyui shop purchase without signup).
// The control (the purchase succeeds on the original code) is the PoC's own test,
// test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64703PatchTest is Test {
    /// Same attack, patched shop: the unsigned purchase reverts, so no item is
    /// recorded and no CREDIT is minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Shop shop = e.shop();
        Credit credit = e.credit();
        assertFalse(shop.hasSignedUp(address(e)), "setup: never signed up");

        vm.expectRevert(bytes("Has not signed up yet"));
        e.run();

        assertEq(credit.balanceOf(address(e)), 0, "no CREDIT minted");
        assertEq(shop.userShopItemPurchases(address(e), 1), 0, "no item recorded");
        assertEq(e.credited(), 0, "credited stays 0");
        assertEq(e.items(), 0, "items stays 0");
        console2.log("patched: buyer CREDIT", credit.balanceOf(address(e)));
    }

    /// The shop still serves users who signed up: each purchase records the item
    /// and mints CREDIT_OUT, and an account that has not signed up is still refused.
    function test_patched_signedUpPurchaseStillWorks() public {
        Credit credit = new Credit();
        Shop shop = new Shop(credit);

        shop.signUp();
        assertTrue(shop.hasSignedUp(address(this)), "signed up");
        shop.purchaseShopItem(1);
        shop.purchaseShopItem(1);
        shop.purchaseShopItem(2);
        assertEq(shop.userShopItemPurchases(address(this), 1), 2, "item 1 bought twice");
        assertEq(shop.userShopItemPurchases(address(this), 2), 1, "item 2 bought once");
        assertEq(credit.balanceOf(address(this)), 300 ether, "100 CREDIT per purchase");

        address other = address(0xBEEF);
        vm.prank(other);
        vm.expectRevert(bytes("Has not signed up yet"));
        shop.purchaseShopItem(1);
        assertEq(credit.balanceOf(other), 0, "unsigned account not paid");

        vm.prank(other);
        shop.signUp();
        vm.prank(other);
        shop.purchaseShopItem(1);
        assertEq(credit.balanceOf(other), 100 ether, "paid after signing up");
        assertEq(shop.userShopItemPurchases(other, 1), 1, "item recorded after signing up");
    }
}
