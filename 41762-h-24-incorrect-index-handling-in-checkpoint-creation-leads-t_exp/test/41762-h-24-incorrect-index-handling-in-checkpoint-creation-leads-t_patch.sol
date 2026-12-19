// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ProtectedListings._createCheckpoint
// returns index_ - 1 when the timestamp is unchanged, the change Sherlock issue 732 recommends.
// Everything else is the vulnerable file, including Exploit and ProtectedListingsFixed.
import "../patch/src/test/41762-h-24-incorrect-index-handling-in-checkpoint-creation-leads-t.sol";

// Patch verification for finding 41762 (same-timestamp checkpoint returns the length).
// The control (the second listing stores index 1 and its 1 CT stays locked) is the PoC's
// own test, test/41762-h-24-incorrect-index-handling-in-checkpoint-creation-leads-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41762PatchTest is Test {
    /// Same run, patched listings: both listings store checkpoint 0, so run()'s check
    /// that the second index is 1 reverts and the deposits are rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Ct ct = e.ct();
        ProtectedListings listings = e.listings();
        assertEq(ct.balanceOf(address(e)), 2 ether, "seed");
        assertEq(ct.balanceOf(address(listings)), 0, "listings start empty");

        vm.expectRevert(bytes("second"));
        e.run();

        assertEq(ct.balanceOf(address(listings)), 0, "nothing stuck");
        assertEq(ct.balanceOf(address(e)), 2 ether, "deposit rolled back");
        assertEq(listings.checkpointLength(e.collection()), 0, "checkpoint rolled back");
        console2.log("patched run reverted; listings CT");
        console2.log(ct.balanceOf(address(listings)));
    }

    /// Two same-timestamp listings both store index 0 and both unlock. A later timestamp
    /// still pushes a new checkpoint, and that listing unlocks too.
    function test_patched_sameTimestampPairUnlocks() public {
        Ct ct = new Ct();
        ProtectedListings listings = new ProtectedListings(ct);
        ct.mint(address(this), 3 ether);
        ct.approve(address(listings), 3 ether);
        address collection = address(0xC011EC);

        ProtectedListings.CreateListing[] memory batch = new ProtectedListings.CreateListing[](2);
        batch[0] = ProtectedListings.CreateListing(collection, 1, 1 ether);
        batch[1] = ProtectedListings.CreateListing(collection, 2, 1 ether);
        listings.createListings(batch);

        assertEq(listings.storedCheckpoint(1), 0, "first index");
        assertEq(listings.storedCheckpoint(2), 0, "second index is the existing slot");
        assertEq(listings.checkpointLength(collection), 1, "one checkpoint");

        uint256 first = listings.unlock(collection, 1);
        uint256 second = listings.unlock(collection, 2);
        assertEq(first, 1 ether, "first returned");
        assertEq(second, 1 ether, "second returned");
        assertEq(ct.balanceOf(address(listings)), 0, "nothing stuck");
        assertEq(ct.balanceOf(address(this)), 3 ether, "both deposits back");

        vm.warp(block.timestamp + 1);
        ProtectedListings.CreateListing[] memory later = new ProtectedListings.CreateListing[](1);
        later[0] = ProtectedListings.CreateListing(collection, 3, 1 ether);
        listings.createListings(later);
        assertEq(listings.storedCheckpoint(3), 1, "new timestamp pushes index 1");
        assertEq(listings.checkpointLength(collection), 2, "second checkpoint");
        assertEq(listings.unlock(collection, 3), 1 ether, "later listing returned");
        assertEq(ct.balanceOf(address(listings)), 0, "later deposit returned");
        assertEq(ct.balanceOf(address(this)), 3 ether, "all three deposits back");
        console2.log("same-timestamp indexes");
        console2.log(listings.storedCheckpoint(1));
        console2.log(listings.storedCheckpoint(2));
        console2.log("later index");
        console2.log(listings.storedCheckpoint(3));
    }
}
