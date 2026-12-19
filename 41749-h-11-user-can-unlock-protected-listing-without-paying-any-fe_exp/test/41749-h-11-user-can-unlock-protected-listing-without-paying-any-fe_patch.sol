// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: adjustPosition divides the nominal amount by the compounded
// factor before it updates tokenTaken. ProtectedListingsFixed and Exploit are
// unchanged. The control is the original test in
// test/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe_exp.sol.
import {Exploit, CollectionToken, Nft, Locker, ProtectedListings} from
    "../patch/src/test/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe.sol";

contract Finding41749PatchTest is Test {
    uint256 constant FAIR = 402055890410801920;
    uint256 constant PRINCIPAL = 0.4 ether;
    uint256 constant FACTOR = 1005139726027004800;
    uint256 constant INTEREST = 2055890410801920;
    uint256 constant DELTA = 397954622270350216;

    /// Same Exploit.run() against the patched listings. The 0.4 ether repayment
    /// no longer clears the debt, so the unlock burn of the remaining interest panics
    /// and the whole call rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.listings().unlockPrice(address(e.nft()), 0), FAIR, "setup price");
        assertEq(e.nft().ownerOf(0), address(e.locker()), "setup nft");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(e.nft().ownerOf(0), address(e.locker()), "nft stays locked");
        assertEq(e.listings().tokenTaken(address(e.nft()), 0), PRINCIPAL, "principal unchanged");
        assertEq(e.listings().unlockPrice(address(e.nft()), 0), FAIR, "price unchanged");
        assertEq(e.listings().feeBurned(), 0, "no fee burned");
        assertEq(e.listings().paid(), 0, "payment rolled back");
        assertEq(e.ct().balanceOf(address(e)), PRINCIPAL, "owner keeps 0.4 ether");
        assertEq(e.ct().balanceOf(address(e.listings())), 0.6 ether, "collateral stays");
    }

    /// An honest partial repay leaves the 2055890410801920 interest, and paying that
    /// interest still unlocks the NFT.
    function test_patched_repayLeavesInterestAndUnlockPaysIt() public {
        CollectionToken ct = new CollectionToken();
        Nft nft = new Nft();
        Locker locker = new Locker(nft, ct);
        ProtectedListings listings = new ProtectedListings(locker, ct);
        ct.mint(address(listings), 0.6 ether);
        ct.mint(address(this), PRINCIPAL + INTEREST);
        nft.mint(address(locker), 0);
        listings.seed(address(nft), address(this));

        assertEq(listings.unlockPrice(address(nft), 0), FAIR, "fair");
        ct.approve(address(listings), PRINCIPAL);
        listings.adjustPosition(address(nft), 0, -int256(PRINCIPAL));

        assertEq(PRINCIPAL * 1e18 / FACTOR, DELTA, "delta");
        assertEq(listings.paid(), PRINCIPAL, "nominal pulled");
        assertEq(listings.tokenTaken(address(nft), 0), PRINCIPAL - DELTA, "principal remainder");
        assertEq(listings.unlockPrice(address(nft), 0), INTEREST, "interest remains");
        assertEq(nft.ownerOf(0), address(locker), "nft still locked");

        ct.approve(address(listings), INTEREST);
        listings.unlockProtectedListing(address(nft), 0, true);
        assertEq(listings.feeBurned(), INTEREST, "interest burned");
        assertEq(nft.ownerOf(0), address(this), "nft returned after the fee");
        assertEq(ct.balanceOf(address(this)), 0, "owner paid principal and interest");
    }

    /// Borrowing more scales the new principal the same way, so the unlock price
    /// rises by the nominal amount (1 wei of truncation) rather than by amount * factor.
    function test_patched_borrowIncreaseTracksNominal() public {
        CollectionToken ct = new CollectionToken();
        Nft nft = new Nft();
        Locker locker = new Locker(nft, ct);
        ProtectedListings listings = new ProtectedListings(locker, ct);
        ct.mint(address(listings), 0.6 ether);
        nft.mint(address(locker), 0);
        listings.seed(address(nft), address(this));

        listings.adjustPosition(address(nft), 0, int256(0.1 ether));

        uint256 incDelta = uint256(0.1 ether) * 1e18 / FACTOR;
        assertEq(incDelta, 99488655567587554, "increase principal");
        assertEq(listings.tokenTaken(address(nft), 0), PRINCIPAL + incDelta, "principal");
        assertEq(listings.unlockPrice(address(nft), 0), 502055890410801919, "price");
        assertEq(ct.balanceOf(address(this)), 0.1 ether, "tokens received");
        assertEq(nft.ownerOf(0), address(locker), "nft stays");
    }
}
