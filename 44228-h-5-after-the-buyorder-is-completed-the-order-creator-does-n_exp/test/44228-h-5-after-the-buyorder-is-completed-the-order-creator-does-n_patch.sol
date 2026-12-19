// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BuyOrder.sellNFT
// transfers the receipt to creator instead of address(this), the destination
// Debita's finding asked for (buyInformation.owner in the real contract).
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/44228-h-5-after-the-buyorder-is-completed-the-order-creator-does-n.sol";

// Patch verification for finding 44228 (filled buy order never delivers the NFT).
// The control (the creator does not receive the NFT on the original code) is the
// PoC's own test, test/44228-h-5-after-the-buyorder-is-completed-the-order-creator-does-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44228PatchTest is Test {
    /// Same run, patched order: the receipt goes to the creator, so the exploit's
    /// check that the order still holds it reverts and the fill is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BuyOrder order = e.order();
        MockToken aero = e.aero();
        MockNFT nft = e.nft();
        Creator creator = e.creator();
        Seller seller = e.seller();

        vm.expectRevert(bytes("NFT stuck in the order"));
        e.run();

        // The run was rolled back: the creator never paid, the seller still holds
        // no minted receipt from this run, and the order was never opened.
        assertEq(aero.balanceOf(address(creator)), 0, "creator unpaid mint rolled back");
        assertEq(aero.balanceOf(address(seller)), 0, "seller not paid");
        assertEq(aero.balanceOf(address(order)), 0, "order holds no AERO");
        assertEq(nft.ownerOf(1), address(0), "receipt not minted");
        assertEq(order.active(), false, "order never opened");
        assertEq(order.creator(), address(0), "no creator recorded");

        // Replay the same fill without the exploit's stuck-NFT require: the
        // creator owns the receipt and the seller is paid.
        aero.mint(address(creator), 1000 ether);
        nft.mint(address(seller), 1);
        creator.open(order, aero);
        seller.sell(order, nft, 1);
        assertEq(nft.ownerOf(1), address(creator), "creator owns the receipt");
        assertEq(aero.balanceOf(address(seller)), 1000 ether, "seller paid");
        assertEq(aero.balanceOf(address(creator)), 0, "creator paid");
        assertEq(order.active(), false, "order closed");
        console2.log("patched owner", nft.ownerOf(1));
        console2.log("patched seller AERO", aero.balanceOf(address(seller)));
        console2.log("patched creator AERO", aero.balanceOf(address(creator)));
    }

    /// An honest fill through the patched sellNFT still pays the seller and
    /// delivers the receipt to the creator who opened the order.
    function test_patched_sellNFTDeliversNftToCreator() public {
        MockToken aero = new MockToken("AERO");
        MockNFT nft = new MockNFT();
        BuyOrder order = new BuyOrder(aero, nft);
        Creator creator = new Creator();
        Seller seller = new Seller();
        aero.mint(address(creator), 1000 ether);
        nft.mint(address(seller), 7);

        creator.open(order, aero);
        assertEq(aero.balanceOf(address(order)), 1000 ether, "escrow");
        assertEq(order.creator(), address(creator), "creator recorded");
        assertTrue(order.active(), "order open");

        seller.sell(order, nft, 7);

        assertEq(nft.ownerOf(7), address(creator), "creator received NFT");
        assertEq(aero.balanceOf(address(seller)), 1000 ether, "seller paid");
        assertEq(aero.balanceOf(address(creator)), 0, "creator paid");
        assertEq(aero.balanceOf(address(order)), 0, "escrow released");
        assertEq(order.active(), false, "order closed");
        assertEq(order.creator(), address(0), "order deleted");
    }
}
