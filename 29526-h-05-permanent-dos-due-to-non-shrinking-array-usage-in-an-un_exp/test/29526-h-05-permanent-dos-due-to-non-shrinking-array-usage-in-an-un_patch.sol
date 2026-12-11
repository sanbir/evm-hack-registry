// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AuctionDemo keeps only the
// highest bid and bidder per token, refunds the outbid bidder at once, and claimAuction no
// longer loops over the bids. This is the design NextGen shipped in NextGenAuctions.sol.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un.sol";

// Patch verification for finding 29526 (C4 2023-10-nextgen H-05, non-shrinking bid array).
// The control (the attack works on the original code) is the PoC's own test,
// test/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un_exp.sol.
//
// Run offline: cd 29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un_exp && forge test --offline -vv
contract NextGenAuctionDosPatchTest is Test {
    uint256 constant TOKEN_ID = 1;

    receive() external payable {}

    /// Places `n` increasing dust bids (1, 2, ..., n wei) from this contract, as the exploit does.
    function _spam(AuctionDemo auction, uint256 tokenId, uint256 n) internal {
        for (uint256 i = 0; i < n; i++) {
            auction.participateToAuction{value: i + 1}(tokenId);
        }
    }

    /// Ends the auction and returns the gas claimAuction used (the exploit's own measurement).
    function _claimGas(AuctionDemo auction, uint256 tokenId) internal returns (uint256) {
        return auction.measureClaimGas(tokenId);
    }

    /// Same attack, patched AuctionDemo: the dust bids no longer pile up, so the run's own
    /// "array inflated" check fails; and claimAuction costs the same whatever the bid count.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.deal(address(exploit), 1 ether);

        vm.expectRevert(bytes("inflated"));
        exploit.run();

        // The harm the PoC extrapolates is claim gas growing with the number of bids.
        // Replay the spam on the exploit's own auction and measure claim gas at 40 and 400 bids.
        AuctionDemo auction = exploit.auction();
        MockMinter minter = exploit.minter();
        MockNFT nft = exploit.nft();
        vm.deal(address(this), 1 ether);

        minter.setAuction(TOKEN_ID, block.timestamp + 365 days, true);
        nft.mint(auction.owner(), TOKEN_ID);
        _spam(auction, TOKEN_ID, exploit.SAMPLE());
        assertEq(auction.bidCount(TOKEN_ID), 0, "no bid list grows");
        assertEq(auction.returnHighestBid(TOKEN_ID), 40, "highest bid 40 wei");
        assertEq(address(auction).balance, 40, "only the highest bid is escrowed");
        uint256 gas40 = _claimGas(auction, TOKEN_ID);

        minter.setAuction(TOKEN_ID + 1, block.timestamp + 365 days, true);
        nft.mint(auction.owner(), TOKEN_ID + 1);
        _spam(auction, TOKEN_ID + 1, 400);
        uint256 gas400 = _claimGas(auction, TOKEN_ID + 1);

        emit log_named_uint("claim gas, 40 bids", gas40);
        emit log_named_uint("claim gas, 400 bids", gas400);
        assertEq(gas400, gas40, "claim gas does not depend on the number of bids");
        assertLt(gas40 * 100, exploit.BLOCK_GAS(), "claim uses under 1% of a block");
        assertEq(nft.ownerOf(TOKEN_ID + 1), address(this), "the 400-bid auction still settles");
    }

    /// Honest auction on the patched contract: an outbid bidder is refunded at once, a lower bid
    /// is rejected, and the claim pays the owner and hands the NFT to the winner.
    function test_patched_outbidRefundAndClaimWork() public {
        MockMinter minter = new MockMinter();
        MockNFT nft = new MockNFT();
        AuctionDemo auction = new AuctionDemo(minter, nft); // owner = this test
        address seller = address(0x5e11e5);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 5 ether);
        vm.deal(bob, 5 ether);

        uint256 end = block.timestamp + 1 days;
        minter.setAuction(TOKEN_ID, end, true);
        nft.mint(seller, TOKEN_ID);

        vm.prank(alice);
        auction.participateToAuction{value: 1 ether}(TOKEN_ID);
        assertEq(auction.returnHighestBidder(TOKEN_ID), alice, "alice leads");

        vm.prank(bob);
        auction.participateToAuction{value: 2 ether}(TOKEN_ID);
        assertEq(alice.balance, 5 ether, "alice refunded in full when outbid");
        assertEq(auction.returnHighestBid(TOKEN_ID), 2 ether, "highest bid 2 ETH");
        assertEq(auction.returnHighestBidder(TOKEN_ID), bob, "bob leads");
        assertEq(address(auction).balance, 2 ether, "escrow holds only bob's bid");

        vm.prank(alice);
        vm.expectRevert();
        auction.participateToAuction{value: 2 ether}(TOKEN_ID); // not higher than 2 ETH

        vm.warp(end);
        uint256 ownerBefore = address(this).balance;
        auction.claimAuction(TOKEN_ID);
        assertEq(nft.ownerOf(TOKEN_ID), bob, "winner gets the NFT");
        assertEq(address(this).balance - ownerBefore, 2 ether, "owner gets the winning bid");
        assertEq(address(auction).balance, 0, "nothing left in escrow");
        assertEq(bob.balance, 3 ether, "bob paid exactly his bid");

        vm.expectRevert();
        auction.claimAuction(TOKEN_ID); // cannot be claimed twice
    }
}
