// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): dropAndCheckpoint leaves
// checkpointCount equal to the live listing count, then returns count - 1. That is
// the order Sherlock issue 243 recommends (checkpoint, then decrement). The write is
// conditional so via-IR keeps it in the source map; a matching checkpoint is unchanged.
// Everything else is the vulnerable file, including ProtectedListingsFixed and the Exploit.
import "../patch/src/test/41745-h-7-user-can-pay-less-protected-listing-fees-sherlock-flayer.sol";

// Patch verification for finding 41745 (protected unlocks get cheaper after a late checkpoint).
// The control (the second unlock pays 0.401 on the original code) is the PoC's own test,
// test/41745-h-7-user-can-pay-less-protected-listing-fees-sherlock-flayer_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41745PatchTest is Test {
    /// Same attack, patched listings: both unlocks cost 0.402, so the exploit's check
    /// for a 0.401 second fee reverts and the 0.001 discount is never kept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CollectionToken token = e.token();
        ProtectedListings listings = e.listings();
        assertEq(token.balanceOf(address(e)), 0, "setup: no tokens");
        assertEq(listings.feesTaken(), 0, "setup: no fees");
        assertEq(listings.listingCount(), 0, "setup: no listings");

        vm.expectRevert(bytes("second fee"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "caller keeps nothing");
        assertEq(token.totalSupply(), 0, "mint rolled back");
        assertEq(listings.feesTaken(), 0, "protocol not underpaid");
        assertEq(listings.listingCount(), 0, "listings unchanged");
        assertEq(listings.checkpointCount(), 0, "checkpoint unchanged");
        assertEq(e.fee0(), 0, "first fee not recorded");
        assertEq(e.fee1(), 0, "second fee not recorded");
        assertEq(e.kept(), 0, "kept not recorded");
        console2.log("patched run reverted; feesTaken");
        console2.log(listings.feesTaken());
    }

    /// An honest owner unlocking both listings pays 0.402 twice. A stranger cannot unlock.
    function test_patched_bothUnlocksChargeFullFee() public {
        CollectionToken token = new CollectionToken();
        ProtectedListings listings = new ProtectedListings(token);
        listings.createTwo(address(this));
        assertEq(listings.listingCount(), 2, "opened");
        assertEq(listings.checkpointCount(), 2, "seeded");
        assertEq(listings.unlockPrice(address(0), 0), 0.402 ether, "price at count 2");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("CallerIsNotOwner"));
        listings.unlockProtectedListing(address(0), 0, true);
        assertEq(listings.listingCount(), 2, "stranger changed nothing");
        assertEq(listings.feesTaken(), 0, "stranger paid nothing");

        uint256 fair = 0.804 ether;
        token.mint(address(this), fair);
        token.approve(address(listings), fair);

        uint256 a = listings.unlockProtectedListing(address(0), 0, true);
        assertEq(a, 0.402 ether, "first fee");
        assertEq(listings.checkpointCount(), 2, "checkpoint is the live count");
        assertEq(listings.listingCount(), 1, "decremented after the checkpoint");
        assertEq(listings.unlockPrice(address(0), 1), 0.402 ether, "second price unchanged");

        uint256 b = listings.unlockProtectedListing(address(0), 1, true);
        assertEq(b, 0.402 ether, "second fee");
        assertEq(token.balanceOf(address(this)), 0, "caller keeps nothing");
        assertEq(listings.feesTaken(), fair, "protocol paid in full");
        assertEq(listings.listingCount(), 0, "both listings closed");
        assertEq(listings.checkpointCount(), 1, "last checkpoint is the count before the second decrement");
        console2.log("honest fees");
        console2.log(a);
        console2.log(b);
        console2.log(listings.feesTaken());
    }
}
