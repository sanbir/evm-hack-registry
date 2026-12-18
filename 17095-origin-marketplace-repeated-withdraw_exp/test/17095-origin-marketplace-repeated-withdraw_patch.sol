// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Marketplace.withdrawListing
// zeroes the listing's deposit before paying it out, the fix Origin shipped in
// V01_Marketplace ("Prevent multiple deposit withdrawals"). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/17095-origin-marketplace-repeated-withdraw.sol";

// Patch verification for finding 17095 (Origin Marketplace: withdrawListing can be
// repeated). The control (the drain succeeds on the original code) is the PoC's own
// test, test/17095-origin-marketplace-repeated-withdraw_exp.sol.
//
// Run offline: forge test --offline -vv
contract RepeatedListingWithdrawPatchTest is Test {
    /// Same run, patched Marketplace: only the first withdrawal pays the 20 deposit,
    /// the next five pay 0, so the exploit's check that it recovered 120 fails and
    /// the marketplace keeps its 100 reserve.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Marketplace marketplace = exploit.marketplace();
        assertEq(marketplace.marketplaceBalance(), 100, "setup: 100 reserve");

        vm.expectRevert(bytes("listing was not withdrawn repeatedly"));
        exploit.run();

        // The run was rolled back: the reserve is intact and nothing was paid out.
        assertEq(marketplace.marketplaceBalance(), 100, "reserve intact");
        assertEq(marketplace.balances(address(exploit)), 0, "attacker paid nothing");
        assertFalse(exploit.confirmed(), "harm not reached");

        // The same steps outside the exploit's final check: six withdrawals of one
        // 20 deposit pay out 20 in total and leave the original 100 reserve.
        vm.startPrank(address(exploit));
        marketplace.createListing(20, address(exploit));
        for (uint256 i = 0; i < 6; i++) {
            marketplace.withdrawListing(0, address(exploit), bytes32(0));
        }
        vm.stopPrank();
        assertEq(marketplace.balances(address(exploit)), 20, "only the deposit comes back");
        assertEq(marketplace.marketplaceBalance(), 100, "reserve untouched");
        assertEq(marketplace.listingDeposit(), 0, "deposit consumed");
        console2.log("recovered after 6 withdrawals", marketplace.balances(address(exploit)));
        console2.log("marketplace reserve", marketplace.marketplaceBalance());
    }

    /// The patched Marketplace still refunds an honest listing: the deposit manager
    /// gets the deposit once, only the deposit manager can withdraw, and a later
    /// listing's deposit can be withdrawn again.
    function test_patched_depositIsRefundedOnce() public {
        Marketplace marketplace = new Marketplace();
        address seller = address(0xBEEF);
        address manager = address(0xCAFE);
        address target = address(0xD00D);

        vm.prank(seller);
        marketplace.createListing(20, manager);
        assertEq(marketplace.marketplaceBalance(), 120, "deposit added to the reserve");

        vm.prank(seller);
        vm.expectRevert(bytes("Must be depositManager"));
        marketplace.withdrawListing(0, target, bytes32(0));

        vm.prank(manager);
        marketplace.withdrawListing(0, target, bytes32(0));
        assertEq(marketplace.balances(target), 20, "deposit refunded");
        assertEq(marketplace.marketplaceBalance(), 100, "reserve back to 100");

        vm.prank(manager);
        marketplace.withdrawListing(0, target, bytes32(0));
        assertEq(marketplace.balances(target), 20, "second withdrawal pays nothing");
        assertEq(marketplace.marketplaceBalance(), 100, "reserve unchanged");

        vm.prank(seller);
        marketplace.createListing(30, manager);
        vm.prank(manager);
        marketplace.withdrawListing(0, target, bytes32(0));
        assertEq(marketplace.balances(target), 50, "new listing's 30 deposit refunded");
        assertEq(marketplace.marketplaceBalance(), 100, "reserve back to 100");
    }
}
