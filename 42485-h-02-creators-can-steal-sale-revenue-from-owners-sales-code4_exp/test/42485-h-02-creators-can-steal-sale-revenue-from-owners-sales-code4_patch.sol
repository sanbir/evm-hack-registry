// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _getFees sets isCreator
// from tokenCreator == seller, the change Foundation shipped after the 2022-02 audit.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.sol";

// Patch verification for finding 42485 (Foundation H-02: creators steal secondary sale revenue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_exp.sol.
//
// Run offline: cd 42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_exp && forge test --offline -vv
contract FoundationH02PatchTest is Test {
    uint256 constant PRICE = 10 ether;
    uint256 constant TOKEN_ID = 1;

    /// Same attack, patched fees: listing the seller as a royalty recipient no longer
    /// flags a creator sale, so run() reverts on its own stolen-revenue assertion
    /// and the seller is never paid 0.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 price = e.PRICE();
        vm.expectRevert(bytes("flagged as creator sale"));
        e.run{value: price}();

        assertEq(address(e.seller()).balance, 0, "seller unpaid because the sale never settled");
        assertEq(address(e.creator()).balance, 0, "creator did not take the sale");
        assertEq(address(e.market()).balance, 0, "market holds no sale ETH");
    }

    /// Honest secondary sale still pays the seller 85% even after a royalty rewrite
    /// that lists the seller among recipients.
    function test_patched_secondarySalePaysSellerAfterRoyaltyRewrite() public {
        NFTMarketFees fees = new NFTMarketFees();
        Creator creator = new Creator();
        Seller seller = new Seller();
        Buyer buyer = new Buyer();
        MutableRoyaltiesNFT nft = new MutableRoyaltiesNFT(address(creator));
        FoundationMarket market = new FoundationMarket(address(fees), address(0xFEE));

        fees.markFirstSale(address(nft), TOKEN_ID);
        creator.rugRoyalties(nft, payable(address(seller)));

        (uint256 fee, uint256 creatorRev, address ownerTo, uint256 ownerRev, bool isCreator) =
            fees.getFees(address(nft), TOKEN_ID, payable(address(seller)), PRICE);
        assertFalse(isCreator, "seller in recipients is not a creator sale");
        assertEq(ownerTo, address(seller), "owner recipient is seller");
        assertEq(fee, 0.5 ether, "secondary fee 5%");
        assertEq(creatorRev, 1 ether, "royalty 10%");
        assertEq(ownerRev, 8.5 ether, "owner share 85%");

        buyer.buy{value: PRICE}(market, address(nft), TOKEN_ID, payable(address(seller)));
        assertEq(address(seller).balance, 8.5 ether, "seller received owner revenue");
        assertEq(address(creator).balance, 1 ether, "creator received the royalty");
        assertEq(address(0xFEE).balance, 0.5 ether, "foundation fee");
    }

    /// A first sale by the creator still pays the creator price minus the 15% primary fee.
    function test_patched_creatorPrimarySaleStillPaysCreator() public {
        NFTMarketFees fees = new NFTMarketFees();
        Creator creator = new Creator();
        Buyer buyer = new Buyer();
        MutableRoyaltiesNFT nft = new MutableRoyaltiesNFT(address(creator));
        FoundationMarket market = new FoundationMarket(address(fees), address(0xFEE));

        (,,, uint256 ownerRev, bool isCreator) =
            fees.getFees(address(nft), TOKEN_ID, payable(address(creator)), PRICE);
        assertTrue(isCreator, "creator selling is a creator sale");
        assertEq(ownerRev, 0, "creator sale leaves ownerRev at 0");

        buyer.buy{value: PRICE}(market, address(nft), TOKEN_ID, payable(address(creator)));
        assertEq(address(creator).balance, 8.5 ether, "creator sale pays price - 15%");
        assertEq(address(0xFEE).balance, 1.5 ether, "primary fee 15%");
    }
}
