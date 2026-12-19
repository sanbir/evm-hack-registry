// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Listings.reserve writes a
// zero Listing over _listings[tokenId] after paying the seller. That is the clear
// Sherlock H-9 asks for with delete (owner, created, duration, floorMultiple all zero).
// ListingsFixed is unchanged.
// Everything else is the vulnerable file, including Exploit and the attack it runs.
import {Exploit, CollectionToken, NFT, Locker, Listings, Actor} from
    "../patch/src/test/41747-h-9-listing-mapping-not-deleted-when-calling-listingsreserv.sol";

// Patch verification for finding 41747 (Listings.reserve leaves the listing in place).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41747-h-9-listing-mapping-not-deleted-when-calling-listingsreserv_exp.sol.
//
// Run offline: forge test --offline -vv
contract ListingReservePatchTest is Test {
    /// Same attack, patched Listings: fillListings finds no listing and reverts,
    /// so run() rolls back. The filler does not receive the NFT and listingCount stays 0.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address seller = address(e.userA());
        address reserver = address(e.userB());
        assertEq(e.collection().balanceOf(seller), 0, "setup: seller");
        assertEq(e.collection().balanceOf(reserver), 0, "setup: reserver");
        assertEq(e.nft().ownerOf(e.TOKEN_ID()), address(0), "setup: nft");
        assertEq(e.listings().listingCount(address(e.nft())), 0, "setup: count");

        vm.expectRevert(bytes("list"));
        e.run();

        assertEq(e.nft().ownerOf(e.TOKEN_ID()), address(0), "filler did not receive the nft");
        assertEq(e.collection().balanceOf(seller), 0, "seller not paid");
        assertEq(e.collection().balanceOf(reserver), 0, "reserver unchanged");
        assertEq(e.collection().balanceOf(address(e)), 0, "filler balance unchanged");
        assertEq(e.listings().listingCount(address(e.nft())), 0, "listingCount not wrapped");
        assertEq(e.sellerBalance(), 0, "no double premium recorded");
        assertEq(e.reserverBalance(), 0, "no 8.8 recorded");
        assertEq(e.count(), 0, "no underflow recorded");
        console2.log("seller", e.collection().balanceOf(seller));
        console2.log("reserver", e.collection().balanceOf(reserver));
        console2.log("listingCount", e.listings().listingCount(address(e.nft())));
        console2.log("nft owner", e.nft().ownerOf(e.TOKEN_ID()));
    }

    /// An ordinary fill still pays the 0.2 premium once. reserve still pays that
    /// premium, drops listingCount to 0, and unlock(withdraw = true) delivers the NFT.
    /// A later fill of the reserved token reverts.
    function test_patched_fillAndReserveWithdrawStillWork() public {
        CollectionToken collection = new CollectionToken();
        NFT nft = new NFT();
        Locker locker = new Locker();
        Listings listings = new Listings(collection, nft, locker);
        Actor seller = new Actor();
        Actor buyer = new Actor();
        nft.setOperator(address(listings));

        nft.mint(address(seller), 1199);
        seller.approveNft(nft, address(listings), 1199);
        seller.call(address(listings), abi.encodeWithSignature("createListing(uint256,uint256)", 1199, 120));
        assertEq(listings.listingCount(address(nft)), 1, "one listing");
        collection.mint(address(buyer), 10 ether);
        buyer.approveToken(collection, address(listings), 10 ether);
        buyer.call(address(listings), abi.encodeWithSignature("fillListings(uint256)", 1199));
        assertEq(nft.ownerOf(1199), address(buyer), "buyer received nft");
        assertEq(collection.balanceOf(address(seller)), 0.2 ether, "fill premium");
        assertEq(collection.balanceOf(address(buyer)), 8.8 ether, "buyer paid 1.2");
        assertEq(listings.listingCount(address(nft)), 0, "fill cleared the count");

        uint256 id2 = 7;
        nft.mint(address(seller), id2);
        seller.approveNft(nft, address(listings), id2);
        seller.call(address(listings), abi.encodeWithSignature("createListing(uint256,uint256)", id2, 120));
        Actor reserver = new Actor();
        collection.mint(address(reserver), 10 ether);
        reserver.approveToken(collection, address(listings), 10 ether);
        uint256 sellerBefore = collection.balanceOf(address(seller));
        reserver.call(address(listings), abi.encodeWithSignature("reserve(uint256)", id2));
        assertEq(collection.balanceOf(address(seller)) - sellerBefore, 0.2 ether, "reserve premium once");
        assertEq(collection.balanceOf(address(reserver)), 8.8 ether, "reserver paid 1.2");
        assertEq(listings.listingCount(address(nft)), 0, "reserve decremented once");
        assertTrue(listings.protected(address(nft), id2), "protected flag set");
        assertEq(listings.reserver(address(nft), id2), address(reserver), "reserver recorded");
        (address listingOwner, uint40 created, uint40 duration, uint256 floorMultiple) =
            listings._listings(address(nft), id2);
        assertEq(listingOwner, address(0), "owner cleared");
        assertEq(created, 0, "created cleared");
        assertEq(duration, 0, "duration cleared");
        assertEq(floorMultiple, 0, "multiple cleared");

        reserver.call(address(listings), abi.encodeWithSignature("unlockProtectedListing(uint256,bool)", id2, true));
        assertEq(nft.ownerOf(id2), address(reserver), "reserver withdrew the nft");
        assertTrue(!listings.protected(address(nft), id2), "protected flag cleared");
        assertEq(listings.reserver(address(nft), id2), address(0), "reserver cleared");
        assertEq(collection.balanceOf(address(seller)), sellerBefore + 0.2 ether, "no second premium");

        collection.mint(address(this), 10 ether);
        collection.approve(address(listings), 10 ether);
        vm.expectRevert(bytes("list"));
        listings.fillListings(id2);
        assertEq(nft.ownerOf(id2), address(reserver), "nft stays with the reserver");
        assertEq(listings.listingCount(address(nft)), 0, "count stays zero");
        assertEq(collection.balanceOf(address(seller)), 0.4 ether, "two listings, one premium each");
        console2.log("seller after two honest sales", collection.balanceOf(address(seller)));
        console2.log("reserver after withdraw", collection.balanceOf(address(reserver)));
        console2.log("listingCount", listings.listingCount(address(nft)));
    }
}
