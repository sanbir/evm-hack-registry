// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StandardPolicyERC1155
// returns makerAsk.amount and requires maker and taker amounts to match, as the
// Code4rena H-01 recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/42876-h-01-standardpolicyerc1155sol-returns-amount-1-instead-of-am.sol";

// Patch verification for finding 42876 (StandardPolicyERC1155 hardcodes amount 1).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42876-h-01-standardpolicyerc1155sol-returns-amount-1-instead-of-am_exp.sol.
//
// Run offline: forge test --offline -vv
contract BlurPolicyAmountPatchTest is Test {
    /// Same attack, patched policy: the buyer receives all 10 units, so the
    /// exploit's check that it got only 1 reverts and the match is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("buyer only got 1 ERC1155"));
        e.run();

        // Constructor state is unchanged: the reverted run transferred nothing.
        assertEq(e.nft().balanceOf(address(e), e.TOKEN_ID()), 0, "buyer got nothing");
        assertEq(e.nft().balanceOf(e.seller(), e.TOKEN_ID()), 10, "seller still holds 10");
        assertEq(e.weth().balanceOf(address(e)), e.PRICE(), "buyer kept 100 WETH");
        assertEq(e.weth().balanceOf(e.seller()), 0, "seller received no WETH");
    }

    /// Honest match of amount=10: buyer pays the listed price and receives all 10 units.
    function test_patched_matchTransfersFullAmount() public {
        StandardPolicyERC1155 policy = new StandardPolicyERC1155();
        BlurExchange exchange = new BlurExchange(policy);
        MockToken weth = new MockToken();
        MockERC1155 nft = new MockERC1155();
        address seller = address(0xA11CE);
        address buyer = address(this);

        nft.mint(seller, 7, 10);
        weth.mint(buyer, 100 ether);
        weth.approve(address(exchange), 100 ether);

        Order memory sell = Order({
            side: Side.Sell,
            trader: seller,
            paymentToken: address(weth),
            collection: address(nft),
            tokenId: 7,
            matchingPolicy: address(policy),
            price: 100 ether,
            amount: 10
        });
        Order memory buy = Order({
            side: Side.Buy,
            trader: buyer,
            paymentToken: address(weth),
            collection: address(nft),
            tokenId: 7,
            matchingPolicy: address(policy),
            price: 100 ether,
            amount: 10
        });

        (bool ok, uint256 price, uint256 tokenId, uint256 amount, AssetType t) =
            policy.canMatchMakerAsk(sell, buy);
        assertTrue(ok, "orders match");
        assertEq(price, 100 ether, "price");
        assertEq(tokenId, 7, "tokenId");
        assertEq(amount, 10, "policy returns order amount");
        assertTrue(t == AssetType.ERC1155);

        exchange.execute(sell, buy);

        assertEq(nft.balanceOf(buyer, 7), 10, "buyer received 10");
        assertEq(nft.balanceOf(seller, 7), 0, "seller delivered 10");
        assertEq(weth.balanceOf(seller), 100 ether, "seller paid in full");
        assertEq(weth.balanceOf(buyer), 0, "buyer paid 100 WETH");
    }
}
