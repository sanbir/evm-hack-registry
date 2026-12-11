// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Treasury.claim() reverts while
// the auction house has an NFT queued or on auction, so the float (and the floor the auction
// lists and settles at) cannot be raised in front of auction creation. Everything else,
// including the Exploit and the attack it runs, is the vulnerable file unchanged.
import {
    Exploit,
    WETH,
    Treasury,
    Auction,
    OwnerSink
} from "../patch/src/test/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low.sol";

// Patch verification for finding 44395 (apDAO C-01, frontrunning auction creation with claim()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44395PatchTest is Test {
    /// Same attack, patched code: the frontrun claim() reverts, so the whole run is rolled
    /// back. The treasury keeps its 100 WETH, the float stays 1 and the floor stays 100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WETH weth = e.weth();
        Treasury treasury = e.treasury();
        Auction auction = e.auction();
        assertEq(treasury.realFloorValue(), 100 ether, "setup: fair floor");
        assertTrue(treasury.claimsLocked(), "setup: owner's NFT is queued");

        vm.expectRevert(bytes("claims locked during auction"));
        e.run();

        assertEq(treasury.floatSupply(), 1, "float not diluted");
        assertEq(treasury.nftOf(address(e)), 0, "nothing claimed");
        assertEq(treasury.claimable(address(e)), 9, "claim still pending");
        assertEq(treasury.realFloorValue(), 100 ether, "floor still 100");
        assertEq(weth.balanceOf(address(treasury)), 100 ether, "treasury keeps 100 WETH");
        assertEq(weth.balanceOf(address(e)), 0, "attacker redeemed nothing");
        assertEq(auction.listedPrice(), 0, "no diluted listing");
    }

    /// Honest flow on the patched code: the auction lists and settles at the full 100 WETH
    /// floor, a claimant is held off while the NFT is on auction, and can claim right after
    /// settlement.
    function test_patched_auctionPaysFullFloorThenClaimsReopen() public {
        WETH weth = new WETH();
        Treasury treasury = new Treasury(weth);
        OwnerSink owner = new OwnerSink();
        Auction auction = new Auction(treasury, weth, address(owner));
        weth.mint(address(treasury), 100 ether);
        address claimant = makeAddr("claimant");
        treasury.setClaimable(claimant, 9);

        auction.createAuction();
        assertEq(auction.listedPrice(), 100 ether, "listed at the full floor");

        vm.prank(claimant);
        vm.expectRevert(bytes("claims locked during auction"));
        treasury.claim();

        auction.settle();
        assertEq(auction.ownerReceived(), 100 ether, "owner paid the full floor");
        assertEq(weth.balanceOf(address(owner)), 100 ether, "owner balance");
        assertFalse(treasury.claimsLocked(), "claims reopen after settlement");

        vm.prank(claimant);
        treasury.claim();
        assertEq(treasury.nftOf(claimant), 9, "claimant minted 9");
        assertEq(treasury.floatSupply(), 9, "float = 1 - 1 redeemed + 9 claimed");
    }

    /// Only the wired auction house can toggle the lock, and the wiring is one-time.
    function test_patched_onlyAuctionHouseControlsLock() public {
        WETH weth = new WETH();
        Treasury treasury = new Treasury(weth);
        Auction auction = new Auction(treasury, weth, address(new OwnerSink()));
        assertEq(treasury.auctionHouse(), address(auction), "wired");

        vm.expectRevert(bytes("only auction house"));
        treasury.setClaimsLocked(false);
        vm.expectRevert(bytes("auction house set"));
        treasury.setAuctionHouse();
        assertTrue(treasury.claimsLocked(), "still locked");
    }
}
