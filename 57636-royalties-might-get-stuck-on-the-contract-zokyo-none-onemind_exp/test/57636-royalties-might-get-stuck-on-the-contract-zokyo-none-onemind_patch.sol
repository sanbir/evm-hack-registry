// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PlatformAuction.handleRoyalties
// subtracts the royalty from the price only when _currencyTransfer reports that it was sent,
// the fix Onemind shipped after the Zokyo audit. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind.sol";

// Patch verification for finding 57636 (Onemind PlatformAuction: unpaid royalty subtracted).
// The control (100 SALE stuck on the original code) is the PoC's own test,
// test/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57636PatchTest is Test {
    address internal constant SELLER = 0x0000000000000000000000000000000000005e11;
    address internal constant COLLECTION_OWNER = address(0xC0FFEE);

    /// Same run, patched auction: the unsent royalty is no longer subtracted, the seller
    /// gets the full 1,000 SALE, so the run's require(sellerGot == 900 ether) reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken currency = e.currency();
        PlatformAuction auction = e.auction();

        vm.expectRevert(bytes("seller"));
        e.run();

        // The run was rolled back: nothing is stuck in the auction.
        assertEq(currency.balanceOf(address(auction)), 0, "nothing stuck (rolled back)");
        assertEq(currency.balanceOf(SELLER), 0, "rolled back");

        // The same sale outside the reverting run: the seller is paid in full, nothing stays.
        currency.mint(address(this), 1000 ether);
        currency.approve(address(auction), 1000 ether);
        auction.renounceOwner();
        auction.settle(1000 ether);
        assertEq(auction.lastRoyalty(), 100 ether, "royalty computed");
        assertEq(auction.lastSent(), false, "royalty not sent to address(0)");
        assertEq(auction.lastProceeds(), 1000 ether, "price not reduced");
        assertEq(currency.balanceOf(SELLER), 1000 ether, "seller paid in full");
        assertEq(currency.balanceOf(address(auction)), 0, "auction holds 0 SALE");
        console2.log("seller received (SALE wei)", currency.balanceOf(SELLER));
        console2.log("auction balance (SALE wei)", currency.balanceOf(address(auction)));
    }

    /// With a live collection owner the royalty is still paid and still subtracted:
    /// owner 100 SALE, seller 900 SALE, auction 0.
    function test_patched_royaltyStillPaidToOwner() public {
        MiniToken currency = new MiniToken();
        vm.prank(COLLECTION_OWNER);
        PlatformAuction auction = new PlatformAuction(currency, SELLER);
        assertEq(auction.collectionOwner(), COLLECTION_OWNER, "owner");

        currency.mint(address(this), 1000 ether);
        currency.approve(address(auction), 1000 ether);
        auction.settle(1000 ether);

        assertEq(auction.lastSent(), true, "royalty sent");
        assertEq(auction.lastProceeds(), 900 ether, "price minus royalty");
        assertEq(currency.balanceOf(COLLECTION_OWNER), 100 ether, "owner got royalty");
        assertEq(currency.balanceOf(SELLER), 900 ether, "seller got the rest");
        assertEq(currency.balanceOf(address(auction)), 0, "nothing stuck");
    }

    /// Two sales back to back, the second after the owner renounced: every SALE paid in
    /// ends with the owner or the seller, none in the auction.
    function test_patched_salesBeforeAndAfterRenounceConserveFunds() public {
        MiniToken currency = new MiniToken();
        vm.prank(COLLECTION_OWNER);
        PlatformAuction auction = new PlatformAuction(currency, SELLER);
        currency.mint(address(this), 1500 ether);
        currency.approve(address(auction), 1500 ether);

        auction.settle(1000 ether);
        auction.renounceOwner();
        auction.settle(500 ether);

        assertEq(currency.balanceOf(COLLECTION_OWNER), 100 ether, "royalty only on first sale");
        assertEq(currency.balanceOf(SELLER), 900 ether + 500 ether, "seller");
        assertEq(currency.balanceOf(address(auction)), 0, "auction holds nothing");
    }
}
