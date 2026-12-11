// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CultureIndex.createPiece
// subtracts the NFTs held by the ERC721 token's minter (the AuctionHouse) from the
// ERC721 supply it snapshots, as Revolution's shipped CultureIndex does. The mock token
// gains VerbsToken's `minter` field and the Exploit's setup sets it to the AuctionHouse;
// run() is unchanged.
import "../patch/src/test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in.sol";

// Patch verification for Code4rena 2023-12 Revolution H-02 (#30089).
// The control (the quorum is inflated on the original code) is the PoC's own test,
// test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract ArtPieceQuorumPatchTest is Test {
    uint256 internal constant WEIGHT = 100;
    uint256 internal constant QUORUM_BPS = 5000;

    /// Same run against the patched CultureIndex: the piece is created with the auctioned
    /// NFT left out, so the exploit's check that it got the inflated 1100e18 supply fails.
    /// Replaying the same steps by hand shows an honest 50% of accessible votes now
    /// reaches quorum.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CultureIndex index = e.index();
        address auctionHouse = e.auctionHouse();
        assertEq(e.erc721().balanceOf(auctionHouse), 1, "one NFT on auction");
        assertEq(e.erc721().minter(), auctionHouse, "AuctionHouse is the minter");

        vm.expectRevert(bytes("inflated totalVotesSupply"));
        e.run();
        assertEq(index.pieceCount(), 0, "run rolled back");

        // Same state, same steps: create the piece while the NFT is on auction, cast 50%.
        uint256 pieceId = index.createPiece();
        (, uint256 tvs, uint256 quorum,,) = index.pieces(pieceId);
        uint256 accessible = index.accessibleVoteSupply(auctionHouse);
        assertEq(accessible, 1000e18, "accessible supply");
        assertEq(tvs, accessible, "totalVotesSupply = accessible supply, not 1100e18");
        assertEq(quorum, 500e18, "quorum = 50% of accessible, not 550e18");

        index.vote(pieceId, (QUORUM_BPS * accessible) / 10_000); // 500e18
        assertTrue(index.hasReachedQuorum(pieceId), "honest 50% reaches quorum");
        console2.log("patched totalVotesSupply", tvs);
        console2.log("patched quorumVotes", quorum);
    }

    /// The patched snapshot still counts every NFT that can vote: a sold NFT counts,
    /// only the one held by the minter is left out, and with no auction (or no minter
    /// set) the full supply is used as before.
    function test_patched_quorumCountsVotableNFTs() public {
        MockERC20Votes erc20 = new MockERC20Votes();
        MockERC721Votes erc721 = new MockERC721Votes();
        CultureIndex index = new CultureIndex(erc20, erc721, WEIGHT, QUORUM_BPS);
        address auctionHouse = address(new AuctionHouse());
        address buyer = makeAddr("buyer");
        erc20.mint(address(this), 1000e18);

        // No minter set, no NFT: the ERC20 supply only.
        (, uint256 tvs0, uint256 q0,,) = index.pieces(index.createPiece());
        assertEq(tvs0, 1000e18, "no NFTs");
        assertEq(q0, 500e18, "50%");

        // Day 2 of the report: NFT 1 sold to a buyer, NFT 2 on auction.
        erc721.setMinter(auctionHouse);
        erc721.mintTo(buyer);
        erc721.mintTo(auctionHouse);
        uint256 day2 = index.createPiece();
        (, uint256 tvs2, uint256 q2,,) = index.pieces(day2);
        assertEq(tvs2, 1100e18, "1000e18 ERC20 + the sold NFT (100e18), auction NFT left out");
        assertEq(q2, 550e18, "50% of 1100e18");
        assertEq(tvs2, index.accessibleVoteSupply(auctionHouse), "matches accessible supply");

        index.vote(day2, 549e18);
        assertFalse(index.hasReachedQuorum(day2), "below 50% fails");
        index.vote(day2, 1e18);
        assertTrue(index.hasReachedQuorum(day2), "exactly 50% passes");

        // Auction settled and nothing minted yet: both NFTs are held by voters.
        MockERC721Votes erc721b = new MockERC721Votes();
        CultureIndex indexB = new CultureIndex(erc20, erc721b, WEIGHT, QUORUM_BPS);
        erc721b.setMinter(auctionHouse);
        erc721b.mintTo(buyer);
        erc721b.mintTo(buyer);
        (, uint256 tvsB, uint256 qB,,) = indexB.pieces(indexB.createPiece());
        assertEq(tvsB, 1200e18, "no auction: every NFT counts");
        assertEq(qB, 600e18, "50% of 1200e18");
    }
}
