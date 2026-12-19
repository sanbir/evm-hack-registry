// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Listings.relist copies the
// caller's listing, then sets created to uint40(block.timestamp), the line Sherlock
// issue 164 adds. Everything else is the vulnerable file, including ListingsFixed,
// Shutdown, and the Exploit run.
import "../patch/src/test/41742-h-4-in-the-listingssolrelist-function-listingcreated-is-not.sol";

// Patch verification for finding 41742 (Listings.relist stores the caller's created).
// The control (created stays uint32.max and shutdown keeps 1000 FLOOR) is the PoC's
// own test, test/41742-h-4-in-the-listingssolrelist-function-listingcreated-is-not_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41742PatchTest is Test {
    /// Same run, patched listings: created is the current timestamp, so the exploit's
    /// check that it stayed at uint32.max reverts and the 1000 FLOOR is not locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FloorToken token = e.token();
        Shutdown shutdown = e.shutdown();
        assertEq(token.balanceOf(address(e)), 1000 ether, "minted to exploit");
        assertEq(token.balanceOf(address(shutdown)), 0, "escrow starts empty");

        vm.expectRevert(bytes("created stamped"));
        e.run();

        assertEq(token.balanceOf(address(shutdown)), 0, "not locked");
        assertEq(token.balanceOf(address(e)), 1000 ether, "1000 still with the exploit");
        assertEq(e.storedCreated(), 0, "run rolled back");
        assertFalse(e.executeReverted(), "flag rolled back");
        console2.log("shutdown balance after reverted run");
        console2.log(token.balanceOf(address(shutdown)));
        console2.log("exploit balance");
        console2.log(token.balanceOf(address(e)));
    }

    /// An honest relist ignores a caller-supplied created. The current owner is still
    /// rejected, and shutdown pays the full 1000 FLOOR escrow once created is now.
    function test_patched_relistStampsCreatedAndShutdownPays() public {
        vm.warp(1_700_000_000);
        FloorToken token = new FloorToken();
        Listings listings = new Listings();
        Shutdown shutdown = new Shutdown(token, listings);
        token.mint(address(this), 1000 ether);
        listings.seed(1, address(0xB0B));

        assertEq(listings.get(1).owner, address(0xB0B), "seed owner");
        assertEq(listings.get(1).created, uint40(block.timestamp), "seed created");

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("CallerIsAlreadyOwner"));
        listings.relist(
            1, Listings.Listing({owner: address(0xB0B), created: uint40(type(uint32).max), duration: 30 days})
        );
        assertEq(listings.get(1).created, uint40(block.timestamp), "owner call did not rewrite created");
        assertEq(listings.get(1).owner, address(0xB0B), "owner unchanged");

        token.transfer(address(shutdown), 1000 ether);
        listings.relist(
            1, Listings.Listing({owner: address(this), created: uint40(type(uint32).max), duration: 30 days})
        );

        Listings.Listing memory stored = listings.get(1);
        assertEq(stored.owner, address(this), "new owner");
        assertEq(stored.duration, 30 days, "duration kept");
        assertEq(stored.created, uint40(block.timestamp), "stamped now");
        assertTrue(stored.created != uint40(type(uint32).max), "caller created ignored");

        uint256 paid = shutdown.execute();
        assertEq(paid, 1000 ether, "paid");
        assertEq(token.balanceOf(address(this)), 1000 ether, "recovered");
        assertEq(token.balanceOf(address(shutdown)), 0, "escrow empty");
        console2.log("stamped created");
        console2.log(stored.created);
        console2.log("paid");
        console2.log(paid);
    }
}
