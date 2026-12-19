// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
import {Exploit, VibeERC721, NFTMintSaleMultiple} from
    "../patch/src/test/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w.sol";

// Patch verification for finding 27820. The control (the occupying mint bricks the
// sale, and the exclusive-minter setup sells id 7) is the PoC's own test.
contract Finding27820PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.nft().minter(), address(e.sale()), "sale is minter");

        vm.deal(address(this), 1 ether);
        vm.expectRevert(bytes("minter"));
        e.run{value: 1 ether}();

        assertEq(e.nft().ownerOf(7), address(0), "id free");
        assertEq(e.sale().sold(), 0, "sold");
        assertEq(e.sale().collected(), 0, "collected");
        assertEq(address(e.sale()).balance, 0, "sale balance");

        address buyer = address(0xB0B);
        e.sale().buyNFT{value: 1 ether}(buyer);
        assertEq(e.nft().ownerOf(7), buyer, "buyer owns id");
        assertEq(e.sale().sold(), 1, "sold after buy");
        assertEq(e.sale().collected(), 1 ether, "collected after buy");
        assertEq(address(e.sale()).balance, 1 ether, "sale holds price");
        console2.log("blocked owner", e.nft().ownerOf(7));
        console2.log("collected wei", e.sale().collected());
    }

    function test_patched_exclusiveMinterStillSells() public {
        VibeERC721 nft = new VibeERC721();
        NFTMintSaleMultiple sale = new NFTMintSaleMultiple(nft, 7, 1 ether);
        assertEq(nft.minter(), address(sale), "minter");

        address intruder = address(0xA11CE);
        vm.prank(intruder);
        vm.expectRevert(bytes("minter set"));
        nft.setMinter(intruder);
        vm.prank(intruder);
        vm.expectRevert(bytes("minter"));
        nft.mintWithId(intruder, 7);

        address buyer = address(0xB0B);
        vm.deal(address(this), 1 ether);
        sale.buyNFT{value: 1 ether}(buyer);
        assertEq(nft.ownerOf(7), buyer, "buyer owns id");
        assertEq(nft.balanceOf(buyer), 1, "buyer balance");
        assertEq(sale.sold(), 1, "sold");
        assertEq(sale.collected(), 1 ether, "collected");
        console2.log("honest collected wei", sale.collected());
        console2.log("honest sold", sale.sold());
    }
}
