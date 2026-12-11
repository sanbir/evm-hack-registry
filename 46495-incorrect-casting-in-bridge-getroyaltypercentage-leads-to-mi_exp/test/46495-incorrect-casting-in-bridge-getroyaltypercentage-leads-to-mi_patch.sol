// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bridge._getRoyaltyPercentage
// converts the royalty for the probe price back into basis points
// (royaltyAmount * 10_000 / PROBE) instead of returning the amount as the percentage.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi.sol";

// Patch verification for finding 46495 (royaltyInfo amount used as the royalty percentage).
// The control (the creator is underpaid on the original code) is the PoC's own test,
// test/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46495PatchTest is Test {
    address internal constant CREATOR = address(0xC0FFEE);

    /// Same run, patched bridge: the 1 ether sale pays the creator the full 1% (1e16), so the
    /// exploit's check that the creator got only 1e15 fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pay pay = e.pay();
        Buyer buyer = e.buyer();

        vm.expectRevert(bytes("callback paid 0.001 ether"));
        e.run();

        // Rolled back: the seller did not get the 0.999 ether, the buyer still holds the sale amount.
        assertEq(pay.balanceOf(address(e)), 0, "seller got nothing from the reverted run");
        assertEq(pay.balanceOf(address(buyer)), 1 ether, "buyer still holds the sale amount");

        // The same 1 ether sale through the same patched bridge pays the creator the fair 1%.
        address seller = makeAddr("seller");
        uint256 paid = e.bridge().executeSale(e.nft(), pay, address(buyer), seller, 1 ether);
        assertEq(paid, 1e16, "royalty is 1% of the sale");
        assertEq(pay.balanceOf(CREATOR), 1e16, "creator gets 0.01 ether, not 0.001");
        assertEq(pay.balanceOf(seller), 1 ether - 1e16, "seller keeps 0.99 ether, not 0.999");
        assertEq(pay.balanceOf(CREATOR), e.bridge().fairRoyalty(1 ether), "creator gets the fair royalty");
        console2.log("creator got", pay.balanceOf(CREATOR));
        console2.log("seller got", pay.balanceOf(seller));
    }

    /// The bridge still settles sales of any size: the creator always gets the NFT's 1%
    /// of the real sale price and the seller the rest.
    function test_patched_royaltyMatchesSalePrice() public {
        Pay pay = new Pay();
        RoyaltyNft nft = new RoyaltyNft(CREATOR);
        Buyer buyer = new Buyer(pay);
        Bridge bridge = new Bridge();
        buyer.approve(address(bridge));

        uint256[3] memory prices = [uint256(1 ether), 3 ether, 250 ether];
        uint256 creatorTotal;
        for (uint256 i; i < prices.length; ++i) {
            address seller = makeAddr(string(abi.encodePacked("seller", vm.toString(i))));
            pay.mint(address(buyer), prices[i]);
            uint256 paid = bridge.executeSale(nft, pay, address(buyer), seller, prices[i]);
            (, uint256 expected) = nft.royaltyInfo(0, prices[i]);
            assertEq(paid, expected, "royalty equals royaltyInfo for the real price");
            assertEq(paid, bridge.fairRoyalty(prices[i]), "royalty is 1%");
            assertEq(pay.balanceOf(seller), prices[i] - expected, "seller gets the rest");
            creatorTotal += expected;
        }
        assertEq(pay.balanceOf(CREATOR), creatorTotal, "creator received every royalty");
        assertEq(pay.balanceOf(address(buyer)), 0, "buyer paid every sale in full");
        console2.log("creator total", creatorTotal);
    }
}
