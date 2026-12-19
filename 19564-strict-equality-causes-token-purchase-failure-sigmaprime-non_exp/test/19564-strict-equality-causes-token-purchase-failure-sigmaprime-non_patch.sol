// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenRoyaltiesHandler.purchased
// accepts a rounded royalty total with purchaseCost >= paid, as Sigma Prime SAT-01
// recommends. Everything else is the vulnerable file, including Exploit and
// TokenRoyaltiesHandlerFixed.
import "../patch/src/test/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non.sol";

// Patch verification for finding 19564 (strict equality reverts a rounded purchase).
// The control (the purchase reverts on the original code) is the PoC's own test,
// test/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19564PatchTest is Test {
    /// Same run, patched handler: purchased succeeds, so Exploit.run's require(!ok)
    /// reverts and the mint does not stay behind without the NFT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken pay = e.pay();
        TokenRoyaltiesHandler handler = e.handler();
        NFT nft = e.nft();
        Royalties royalties = e.royalties();

        vm.expectRevert(bytes("buy should revert"));
        e.run();

        // The run was rolled back. The constructor still holds token 1; the 10001
        // mint did not stick, and no royalty was recorded.
        assertEq(pay.balanceOf(address(handler)), 0, "mint rolled back");
        assertEq(nft.ownerOf(1), address(handler), "delivery rolled back");
        assertFalse(handler.delivered(), "delivered flag rolled back");
        assertEq(handler.totalPaid(), 0, "totalPaid rolled back");
        assertEq(royalties.recorded(e.royaltyA()), 0, "royalty A rolled back");
        assertEq(royalties.recorded(e.royaltyB()), 0, "royalty B rolled back");
        console2.log("patched run rolled back; handler PAY");
        console2.log(pay.balanceOf(address(handler)));
    }

    /// An honest purchased() of 10001 delivers the NFT and records 5000 + 5000.
    /// An even cost of 10000 still splits exactly. This handler records royalties
    /// and does not transfer PAY.
    function test_patched_roundedPurchaseDeliversNft() public {
        MockToken pay = new MockToken(0);
        Royalties royalties = new Royalties();
        NFT nft = new NFT();
        Buyer buyer = new Buyer();
        Receiver a = new Receiver();
        Receiver b = new Receiver();
        TokenRoyaltiesHandler handler = new TokenRoyaltiesHandler(
            address(pay), address(royalties), address(nft), address(buyer), address(a), address(b)
        );
        assertEq(handler.bps(0), 5000, "bps A");
        assertEq(handler.bps(1), 5000, "bps B");

        nft.mint(address(handler), 1);
        pay.mint(address(handler), 10001);
        handler.purchased(1, 10001);

        assertTrue(handler.delivered(), "delivered");
        assertEq(nft.ownerOf(1), address(buyer), "buyer owns token 1");
        assertEq(handler.totalPaid(), 10000, "rounded total");
        assertEq(royalties.recorded(address(a)), 5000, "royalty A");
        assertEq(royalties.recorded(address(b)), 5000, "royalty B");
        assertEq(pay.balanceOf(address(handler)), 10001, "PAY is recorded, not transferred");
        console2.log("patched 10001 totalPaid");
        console2.log(handler.totalPaid());

        nft.mint(address(handler), 2);
        pay.mint(address(handler), 10000);
        handler.purchased(2, 10000);

        assertEq(nft.ownerOf(2), address(buyer), "buyer owns token 2");
        assertEq(handler.totalPaid(), 10000, "exact split");
        assertEq(royalties.recorded(address(a)), 10000, "royalty A accumulated");
        assertEq(royalties.recorded(address(b)), 10000, "royalty B accumulated");
        assertEq(pay.balanceOf(address(handler)), 20001, "second payment also retained");
        console2.log("patched 10000 totalPaid");
        console2.log(handler.totalPaid());
    }
}
