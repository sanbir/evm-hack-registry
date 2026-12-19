// SPDX-License-Identifier: MIT
pragma solidity ^0.8.21;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched MuseumOfMahomes: mint() uses `>` so nextId + amount == MAX_SUPPLY is allowed.
// The Exploit is unchanged. The original test is the control.
import "../patch/src/test/26477-h-01-last-nft-from-the-supply-cant-be-minted-pashov-none-mus.sol";

contract MuseumOfMahomesLastNftPatchTest is Test {
    address internal constant BUYER = address(0xB0B);

    /// Same run, patched museum: the final mint succeeds, so the run's check that
    /// it failed reverts and the museum is left empty. That same museum can then
    /// mint tokenId MAX_SUPPLY-1.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MuseumOfMahomes museum = exploit.museum();
        uint256 maxSupply = exploit.MAX_SUPPLY();

        assertEq(museum.totalSupply(), 0, "empty before run");
        assertEq(museum.nextId(), 0, "nextId starts at 0");
        assertEq(museum.price(), 1, "price set in the constructor");
        assertTrue(museum.treasury(address(exploit)), "harness is treasury");
        assertEq(museum.ownerOf(maxSupply - 1), address(0), "token 4 unminted");

        vm.expectRevert(bytes("last NFT was mintable - bug absent"));
        exploit.run();

        assertEq(museum.totalSupply(), 0, "run rolled back");
        assertEq(museum.nextId(), 0, "nextId rolled back");
        assertFalse(exploit.lastNftUnmintable(), "flag stays false");
        assertEq(museum.ownerOf(maxSupply - 1), address(0), "token 4 still unminted");

        vm.prank(address(exploit));
        museum.mint(BUYER, maxSupply, false);
        assertEq(museum.totalSupply(), maxSupply, "full supply");
        assertEq(museum.nextId(), maxSupply, "nextId at the cap");
        assertEq(museum.balanceOf(BUYER), maxSupply, "buyer holds every token");
        assertEq(museum.ownerOf(maxSupply - 1), BUYER, "tokenId 4 minted");
        console2.log("patched full supply", museum.totalSupply());
        console2.log("owner of last token", museum.ownerOf(maxSupply - 1));
    }

    /// A paying buyer can mint all five tokens, including tokenId 4, and one more
    /// still reverts. A treasury mint of exactly MAX_SUPPLY in one call does too.
    function test_patched_fullSupplyCanBeMinted() public {
        MuseumOfMahomes museum = new MuseumOfMahomes();
        museum.setPrice(1 ether);
        vm.deal(BUYER, 10 ether);

        vm.prank(BUYER);
        vm.expectRevert(MuseumOfMahomes.Unauthorized.selector);
        museum.setPrice(2 ether);
        assertEq(museum.price(), 1 ether, "price unchanged");

        vm.startPrank(BUYER);
        vm.expectRevert(MuseumOfMahomes.WrongEthAmount.selector);
        museum.mint{value: 0}(BUYER, 1, false);

        vm.expectRevert(MuseumOfMahomes.MintZero.selector);
        museum.mint{value: 0}(BUYER, 0, false);

        vm.expectRevert(MuseumOfMahomes.WrongBoxSetMultiple.selector);
        museum.mint{value: 1 ether}(BUYER, 1, true);
        assertEq(museum.totalSupply(), 0, "rejected mints wrote nothing");
        assertEq(BUYER.balance, 10 ether, "rejected payments returned");

        museum.mint{value: 4 ether}(BUYER, 4, false);
        assertEq(museum.totalSupply(), 4, "four minted");
        assertEq(museum.nextId(), 4, "one slot left");
        assertEq(museum.ownerOf(0), BUYER, "token 0");
        assertEq(museum.ownerOf(3), BUYER, "token 3");
        assertEq(museum.ownerOf(4), address(0), "token 4 still open");

        museum.mint{value: 1 ether}(BUYER, 1, false);
        assertEq(museum.totalSupply(), 5, "supply filled");
        assertEq(museum.nextId(), 5, "nextId at the cap");
        assertEq(museum.balanceOf(BUYER), 5, "buyer holds five");
        assertEq(museum.ownerOf(4), BUYER, "last token minted");
        assertEq(address(museum).balance, 5 ether, "paid 5 ether");
        assertEq(BUYER.balance, 5 ether, "buyer spent 5 ether");

        vm.expectRevert(MuseumOfMahomes.ExceedsMaxSupply.selector);
        museum.mint{value: 1 ether}(BUYER, 1, false);
        vm.stopPrank();

        assertEq(museum.totalSupply(), 5, "sixth mint did not land");
        assertEq(address(museum).balance, 5 ether, "sixth payment returned");
        assertEq(BUYER.balance, 5 ether, "buyer still has 5 ether");

        MuseumOfMahomes treasuryMint = new MuseumOfMahomes();
        treasuryMint.setPrice(1 ether);
        treasuryMint.setTreasury(address(this), true);
        treasuryMint.mint(address(this), 5, false);
        assertEq(treasuryMint.totalSupply(), 5, "one call fills the supply");
        assertEq(treasuryMint.ownerOf(4), address(this), "tokenId 4 from the batch");
        assertEq(treasuryMint.balanceOf(address(this)), 5, "five from one mint");
        assertEq(address(treasuryMint).balance, 0, "treasury pays nothing");

        vm.expectRevert(MuseumOfMahomes.ExceedsMaxSupply.selector);
        treasuryMint.mint(address(this), 1, false);
        assertEq(treasuryMint.totalSupply(), 5, "cap holds");
        console2.log("paying totalSupply", museum.totalSupply());
        console2.log("treasury totalSupply", treasuryMint.totalSupply());
    }
}
