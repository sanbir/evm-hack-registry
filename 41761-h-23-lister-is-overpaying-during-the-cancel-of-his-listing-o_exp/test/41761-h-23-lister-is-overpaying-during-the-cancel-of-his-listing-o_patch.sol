// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Listings.cancelListings
// subtracts fees as well as refund, the line Sherlock issue 705 adds. Everything else
// is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/41761-h-23-lister-is-overpaying-during-the-cancel-of-his-listing-o.sol";

// Patch verification for finding 41761 (Listings.cancelListings charges used tax twice).
// The control (a 0.9 COL pull, an empty lister, and a 1 COL burn) is the PoC's own test,
// test/41761-h-23-lister-is-overpaying-during-the-cancel-of-his-listing-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41761PatchTest is Test {
    address internal constant BURN = 0x000000000000000000000000000000000000dEaD;

    /// Same run, patched listings: requiredAmount is 0.8 COL, so the exploit's check
    /// that it pulled 0.9 COL reverts and the 1 COL burn does not land.
    function test_patched_exploitBlocked() public {
        vm.warp(1_700_000_000);
        Exploit e = new Exploit();
        ColToken token = e.token();
        assertEq(token.balanceOf(address(e)), 0, "lister starts empty");
        assertEq(token.balanceOf(BURN), 0, "burn starts empty");
        assertEq(token.balanceOf(address(e.fees())), 0, "sink starts empty");

        vm.expectRevert(bytes("required"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "lister unchanged");
        assertEq(token.balanceOf(BURN), 0, "1 COL not burned");
        assertEq(token.balanceOf(address(e.fees())), 0, "sink unchanged");
        assertEq(e.listings().lastRequired(), 0, "0.9 pull not recorded");
        assertEq(e.listings().lastFees(), 0, "fees rolled back");
        assertEq(e.listings().lastRefund(), 0, "refund rolled back");
        console2.log("burn after reverted run");
        console2.log(token.balanceOf(BURN));
        console2.log("lastRequired");
        console2.log(e.listings().lastRequired());
    }

    /// Halfway through the term the lister returns only the 0.8 COL they received.
    /// A fresh listing still returns 0.8 COL and burns the full 1 COL, because none
    /// of the prepaid tax has been used. A stranger and a dutch listing are still rejected.
    function test_patched_cancelReturnsOnlyProceeds() public {
        vm.warp(1_700_000_000);
        (ColToken token, FeeSink fees, Listings listings) = _stack();
        _cancel(listings, token, 7 days, 14 days, 0.9 ether);

        assertEq(listings.lastRequired(), 0.8 ether, "pulls 0.8");
        assertEq(listings.lastFees(), 0.1 ether, "used tax");
        assertEq(listings.lastRefund(), 0.1 ether, "unused tax");
        assertEq(token.balanceOf(address(this)), 0.1 ether, "pocket kept");
        assertEq(token.balanceOf(BURN), 0.9 ether, "burns 1 COL minus the used tax");
        assertEq(token.balanceOf(address(fees)), 0.1 ether, "used tax to the sink");
        assertEq(token.balanceOf(address(listings)), 0, "listings empty");
        assertEq(listings.listingCount(address(token)), 0, "listing removed");

        (ColToken exact, FeeSink exactFees, Listings exactListings) = _stack();
        _cancel(exactListings, exact, 7 days, 14 days, 0.8 ether);
        assertEq(exactListings.lastRequired(), 0.8 ether, "exact proceeds cover the charge");
        assertEq(exact.balanceOf(address(this)), 0, "nothing left to take");
        assertEq(exact.balanceOf(BURN), 0.9 ether, "same burn");
        assertEq(exact.balanceOf(address(exactFees)), 0.1 ether, "same fee");

        (ColToken fresh, FeeSink freshFees, Listings freshListings) = _stack();
        _cancel(freshListings, fresh, 0, 14 days, 0.8 ether);
        assertEq(freshListings.lastRequired(), 0.8 ether, "unused tax is not billed");
        assertEq(freshListings.lastFees(), 0, "nothing used");
        assertEq(freshListings.lastRefund(), 0.2 ether, "full prepaid tax unused");
        assertEq(fresh.balanceOf(address(this)), 0, "returned the 0.8 received");
        assertEq(fresh.balanceOf(BURN), 1 ether, "full unit burned when no fee is due");
        assertEq(fresh.balanceOf(address(freshFees)), 0, "sink gets nothing");

        (ColToken guarded, , Listings guardedListings) = _stack();
        guardedListings.seedAgedListing(address(guarded), 1, address(this), 7 days, 14 days);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(Listings.CallerIsNotOwner.selector, address(this)));
        guardedListings.cancelListings(address(guarded), ids, false);
        assertEq(guardedListings.listingCount(address(guarded)), 1, "stranger did not cancel");

        (ColToken dutch, , Listings dutchListings) = _stack();
        dutchListings.seedAgedListing(address(dutch), 1, address(this), 0, 1 days);
        vm.expectRevert(Listings.CannotCancelListingType.selector);
        dutchListings.cancelListings(address(dutch), ids, false);
        assertEq(dutchListings.listingCount(address(dutch)), 1, "dutch listing stays");

        console2.log("halfway required");
        console2.log(listings.lastRequired());
        console2.log("halfway burn");
        console2.log(token.balanceOf(BURN));
        console2.log("pocket");
        console2.log(token.balanceOf(address(this)));
        console2.log("fresh burn");
        console2.log(fresh.balanceOf(BURN));
    }

    function _stack() internal returns (ColToken token, FeeSink fees, Listings listings) {
        token = new ColToken();
        TaxCalculator tax = new TaxCalculator();
        fees = new FeeSink(token);
        Locker locker = new Locker(token, tax, fees);
        listings = new Listings(locker, new ProtectedListings());
    }

    function _cancel(Listings listings, ColToken token, uint256 elapsed, uint32 duration, uint256 listerBal) internal {
        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        listings.seedAgedListing(address(token), 1, address(this), elapsed, duration);
        token.mint(address(listings), 0.2 ether);
        token.mint(address(this), listerBal);
        token.approve(address(listings), type(uint256).max);
        listings.cancelListings(address(token), ids, false);
    }
}
