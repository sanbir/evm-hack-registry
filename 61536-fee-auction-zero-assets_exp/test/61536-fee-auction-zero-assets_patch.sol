// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeAuction.buy reverts
// when the basket balance is zero, the short-term check Trail of Bits recommended
// for TOB-CAP-13. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/61536-fee-auction-zero-assets.sol";

// Patch verification for finding 61536 (fee auction charges for zero assets).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61536-fee-auction-zero-assets_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeAuctionZeroAssetsPatchTest is Test {
    /// Same attack, patched FeeAuction: the second buy reverts, so run() rolls back
    /// and the losing caller is never charged for an empty basket.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        FeeAuction auction = exploit.auction();

        vm.expectRevert(bytes("zero assets"));
        exploit.run();

        // run() rolled back to constructor state: the first buy is undone as well.
        assertEq(auction.assetBalance(), 100, "basket restored");
        assertEq(auction.totalPaid(), 0, "nobody charged");
        assertEq(auction.auctionPrice(), 1, "price unchanged");
        assertEq(exploit.victimOutput(), 0, "victim snapshot unset");
        assertFalse(exploit.confirmed(), "harm invariant not recorded");
    }

    /// An honest buyer still receives the full basket. A later buy against the
    /// emptied basket reverts and does not charge again or double the price.
    function test_patched_honestBuyStillPaysOutBasket() public {
        FeeAuction auction = new FeeAuction();

        uint256[] memory bought = auction.buy();
        assertEq(bought.length, 1, "one basket asset");
        assertEq(bought[0], 100, "buyer receives 100");
        assertEq(auction.assetBalance(), 0, "basket emptied");
        assertEq(auction.totalPaid(), 1, "opening price charged");
        assertEq(auction.auctionPrice(), 2, "price doubles after a real sale");

        vm.expectRevert(bytes("zero assets"));
        auction.buy();
        assertEq(auction.totalPaid(), 1, "empty buy charges nothing");
        assertEq(auction.auctionPrice(), 2, "empty buy leaves the price");
        assertEq(auction.assetBalance(), 0, "basket stays empty");
    }
}
