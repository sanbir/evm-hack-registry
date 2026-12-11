// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SellerFinancing._validateSaleOrder
// requires the offer to hold exactly one item, the WETH leg, as NiftyApes did in commit
// 9640068 (PR #29, "add seaport order validation for only one order.offer item").
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty.sol";

// Patch verification for finding 60495 (a second Seaport offer item is locked in seller financing).
// The control (the extra token is locked on the original code) is the PoC's own test,
// test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60495PatchTest is Test {
    address internal constant BUYER = address(0xBEEF);

    /// Same attack, patched SellerFinancing: the two-item offer is rejected before any token
    /// is pulled, so the seller keeps its 500 SIDE and 1 WETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token weth = e.weth();
        Token extra = e.extra();
        SellerFinancing fin = e.financing();

        vm.expectRevert(bytes("InvalidOfferLength"));
        e.run();

        // Nothing was pulled: the seller keeps both tokens, the financing contract holds none.
        assertEq(extra.balanceOf(address(e)), 500 ether, "seller keeps 500 SIDE");
        assertEq(extra.balanceOf(address(fin)), 0, "no SIDE locked");
        assertEq(weth.balanceOf(address(e)), 1 ether, "seller keeps 1 WETH");
        assertEq(weth.balanceOf(address(fin)), 0, "no WETH held");
        assertEq(weth.balanceOf(BUYER), 0, "order not filled");
        assertEq(e.stuck(), 0, "stuck not recorded");
    }

    /// An honest single-item WETH order is still filled: the WETH leg is pulled from the
    /// seller and forwarded to the buyer, and nothing stays in the financing contract.
    function test_patched_singleWethOfferStillFills() public {
        Token weth = new Token("Wrapped Ether", "WETH", 18);
        SellerFinancing fin = new SellerFinancing(weth);
        weth.mint(address(this), 1 ether);
        weth.approve(address(fin), 1 ether);

        SellerFinancing.OfferItem[] memory offer = new SellerFinancing.OfferItem[](1);
        offer[0] = SellerFinancing.OfferItem(address(weth), 1 ether);
        fin.fulfillOrder(offer, 1 ether);

        assertEq(weth.balanceOf(BUYER), 1 ether, "buyer received the WETH leg");
        assertEq(weth.balanceOf(address(this)), 0, "seller paid the WETH leg");
        assertEq(weth.balanceOf(address(fin)), 0, "nothing left in financing");
    }

    /// The checks that were already there still hold: an empty offer, a non-WETH first item
    /// and a WETH amount that does not match are rejected as before.
    function test_patched_existingChecksUnchanged() public {
        Token weth = new Token("Wrapped Ether", "WETH", 18);
        Token extra = new Token("Side Token", "SIDE", 18);
        SellerFinancing fin = new SellerFinancing(weth);

        SellerFinancing.OfferItem[] memory empty = new SellerFinancing.OfferItem[](0);
        vm.expectRevert(bytes("offer"));
        fin.fulfillOrder(empty, 1 ether);

        SellerFinancing.OfferItem[] memory side = new SellerFinancing.OfferItem[](1);
        side[0] = SellerFinancing.OfferItem(address(extra), 1 ether);
        vm.expectRevert(bytes("weth"));
        fin.fulfillOrder(side, 1 ether);

        SellerFinancing.OfferItem[] memory wrongAmount = new SellerFinancing.OfferItem[](1);
        wrongAmount[0] = SellerFinancing.OfferItem(address(weth), 2 ether);
        vm.expectRevert(bytes("weth amount"));
        fin.fulfillOrder(wrongAmount, 1 ether);
    }
}
