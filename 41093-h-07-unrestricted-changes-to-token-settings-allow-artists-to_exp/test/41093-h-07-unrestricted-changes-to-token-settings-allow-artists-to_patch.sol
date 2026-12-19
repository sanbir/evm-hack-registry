// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateArtSettings
// reverts when royaltyBPS is above 2000 and no longer writes soulbound or the URI.
// The corrected freeze path is unchanged. Everything else is the vulnerable file,
// including Exploit and the run it performs.
import "../patch/src/test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to.sol";

// Patch verification for finding 41093 (PhiFactory.updateArtSettings).
// The control (the 10000 bps edit succeeds on the original code) is the PoC's own test,
// test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41093PatchTest is Test {
    function _art(PhiFactory factory)
        internal
        view
        returns (bool soul, string memory uri, uint256 maxSupply, uint256 minted)
    {
        (, , maxSupply, , , , soul, uri, minted) = factory.art();
    }

    /// Same attack, patched factory: 10000 bps is rejected, so run() fails its
    /// require that the hike was stored. A direct go() still settles the sale
    /// at the original 500 bps.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stack s = e.stack();
        assertEq(s.token().balanceOf(address(s.buyer())), 1000e18, "buyer funded");
        (uint32 bpsBefore,) = s.nft().royalties();
        assertEq(bpsBefore, 500, "mint royalty");
        (bool soulBefore, string memory uriBefore,, uint256 mintedBefore) = _art(s.factory());
        assertFalse(soulBefore, "soulbound at creation");
        assertEq(uriBefore, "ipfs://original", "uri at creation");
        assertEq(mintedBefore, 1, "already minted");

        vm.expectRevert(bytes("updated"));
        e.run();

        assertEq(s.token().balanceOf(address(s)), 0, "artist received nothing");
        assertEq(s.token().balanceOf(address(s.seller())), 0, "seller still unpaid");
        assertEq(s.token().balanceOf(address(s.buyer())), 1000e18, "buyer kept the price");
        assertEq(s.nft().balanceOf(address(s.seller())), 1, "nft stayed with the seller");
        (uint32 bps,) = s.nft().royalties();
        assertEq(bps, 500, "royalty stayed 500 bps");
        assertEq(s.market().lastCut(), 0, "no sale committed");
        assertFalse(s.updated(), "hike not stored");
        (bool soul, string memory uri,,) = _art(s.factory());
        assertFalse(soul, "soulbound unchanged");
        assertEq(uri, "ipfs://original", "uri unchanged");

        // The same update and sale, without the exploit's require that the hike succeeded.
        Stack direct = new Stack(false);
        direct.go();
        (uint32 bps2,) = direct.nft().royalties();
        assertFalse(direct.updated(), "post-mint 10000 bps rejected");
        assertEq(bps2, 500, "direct royalty stayed 500");
        assertEq(direct.token().balanceOf(address(direct)), 50e18, "artist royalty");
        assertEq(direct.token().balanceOf(address(direct.seller())), 950e18, "seller proceeds");
        assertEq(direct.token().balanceOf(address(direct.buyer())), 0, "buyer paid");
        assertEq(direct.market().lastCut(), 50e18, "cut");
        assertEq(direct.nft().balanceOf(address(direct.buyer())), 1, "nft moved");
        (bool soul2, string memory uri2,,) = _art(direct.factory());
        assertFalse(soul2, "direct soulbound");
        assertEq(uri2, "ipfs://original", "direct uri");

        console2.log("patched run reverted; direct sale artist");
        console2.log(direct.token().balanceOf(address(direct)));
        console2.log("direct sale seller");
        console2.log(direct.token().balanceOf(address(direct.seller())));
    }

    /// An artist can still set a royalty of 2000 bps, including after mint.
    /// Soulbound and the URI arguments are ignored. 2001 bps and 10000 bps revert.
    function test_patched_cappedRoyaltyUpdateLeavesSoulboundAndUri() public {
        MockToken token = new MockToken();
        ArtNFT nft = new ArtNFT();
        PhiFactory factory = new PhiFactory(address(this), address(nft), false);
        nft.setFactory(address(factory));
        factory.initRoyalty();
        (uint32 mintedBps,) = nft.royalties();
        assertEq(mintedBps, 500, "creation royalty");

        factory.updateArtSettings(
            1,
            "ipfs://ignored",
            address(this),
            40,
            0,
            0,
            type(uint64).max,
            true,
            RoyaltyConfiguration({ royaltyBPS: 2_000, royaltyRecipient: address(this) })
        );
        (uint32 bps, address recipient) = nft.royalties();
        assertEq(bps, 2_000, "20% stored");
        assertEq(recipient, address(this), "recipient");
        (bool soul, string memory uri, uint256 maxSupply, uint256 minted) = _art(factory);
        assertEq(maxSupply, 40, "supply still editable");
        assertFalse(soul, "soulbound not updated");
        assertEq(uri, "ipfs://original", "uri not updated");
        assertEq(minted, 0, "not minted yet");

        vm.expectRevert(bytes("cap"));
        factory.updateArtSettings(
            1,
            "ipfs://nope",
            address(this),
            40,
            0,
            0,
            type(uint64).max,
            true,
            RoyaltyConfiguration({ royaltyBPS: 2_001, royaltyRecipient: address(this) })
        );
        (bps,) = nft.royalties();
        assertEq(bps, 2_000, "2001 bps rejected");

        Payer seller = new Payer();
        Payer buyer = new Payer();
        factory.mint(address(seller));
        assertEq(nft.balanceOf(address(seller)), 1, "minted");

        vm.expectRevert(bytes("cap"));
        factory.updateArtSettings(
            1,
            "ipfs://hijack",
            address(this),
            40,
            0,
            0,
            type(uint64).max,
            true,
            RoyaltyConfiguration({ royaltyBPS: 10_000, royaltyRecipient: address(this) })
        );
        (bps,) = nft.royalties();
        assertEq(bps, 2_000, "post-mint 100% rejected");
        (soul, uri, maxSupply, minted) = _art(factory);
        assertFalse(soul, "soulbound still false");
        assertEq(uri, "ipfs://original", "uri still original");
        assertEq(maxSupply, 40, "supply unchanged by the revert");
        assertEq(minted, 1, "mint counted");

        Market market = new Market(address(token), address(nft), address(seller), address(buyer));
        seller.approveNft(address(nft), address(market));
        token.mint(address(buyer), 1000e18);
        buyer.approveToken(address(token), address(market));
        market.settle(1000e18);

        assertEq(token.balanceOf(address(this)), 200e18, "20% of 1000e18");
        assertEq(token.balanceOf(address(seller)), 800e18, "seller proceeds");
        assertEq(token.balanceOf(address(buyer)), 0, "buyer paid");
        assertEq(market.lastCut(), 200e18, "cut");
        assertEq(nft.balanceOf(address(buyer)), 1, "nft transferred");
        console2.log("honest 2000 bps artist");
        console2.log(token.balanceOf(address(this)));
        console2.log("honest 2000 bps seller");
        console2.log(token.balanceOf(address(seller)));
    }
}
