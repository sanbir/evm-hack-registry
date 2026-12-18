// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LooksRareAdapter.getAskOrderInfo
// requires makerAsk.price == takerBid.price, so the price the pool charges the buyer is the
// price the exchange step pays out. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with.sol";

// Patch verification for finding 15983 (ParaSpace H-10, executeBuyWithCredit drain).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with_exp.sol.
//
// Run: forge test --offline -vv
contract ExecuteBuyWithCreditPatchTest is Test {
    /// Same attack, patched adapter: maker 10 / taker 1000 is rejected before the pool
    /// charges anything, so the pool keeps its 990 DAI.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 dai = exploit.dai();
        MockNFT nft = exploit.nft();
        address pool = address(exploit.pool());
        address attacker = address(exploit.attacker());

        vm.expectRevert(bytes("INVALID_MARKETPLACE_ORDER"));
        exploit.run();

        assertEq(dai.balanceOf(pool), 990 ether, "pool keeps its 990 DAI");
        assertEq(dai.balanceOf(attacker), 10 ether, "attacker still has only its 10 DAI");
        assertEq(nft.ownerOf(1), attacker, "NFT not moved");
    }

    /// The marketplace still works: a consistent order (maker price == taker price) is
    /// charged in full to the buyer and paid to the seller, and the NFT changes hands.
    /// The pool's own inventory is untouched.
    function test_patched_honestBuyWithMatchingPrices() public {
        MockERC20 dai = new MockERC20();
        MockNFT nft = new MockNFT();
        LooksRareAdapter adapter = new LooksRareAdapter();
        PoolMarketplace pool = new PoolMarketplace(dai, adapter);

        address seller = makeAddr("seller");
        address buyer = makeAddr("buyer");
        dai.mint(address(pool), 990 ether);
        dai.mint(buyer, 100 ether);
        nft.mint(seller, 7);

        MakerOrder memory makerAsk = MakerOrder({
            isOrderAsk: true, signer: seller, collection: address(nft), price: 100 ether, tokenId: 7, currency: address(dai)
        });
        TakerOrder memory takerBid = TakerOrder({isOrderAsk: false, taker: buyer, price: 100 ether, tokenId: 7});
        bytes memory payload = abi.encode(takerBid, makerAsk);

        OrderInfo memory info = adapter.getAskOrderInfo(payload, address(0));
        assertEq(info.maker, seller, "maker");
        assertEq(info.consideration[0].startAmount, 100 ether, "consideration = agreed price");

        vm.startPrank(buyer);
        dai.approve(address(pool), 100 ether);
        pool.buyWithCredit(payload, 0, buyer);
        vm.stopPrank();

        assertEq(dai.balanceOf(buyer), 0, "buyer paid 100");
        assertEq(dai.balanceOf(seller), 100 ether, "seller received 100");
        assertEq(dai.balanceOf(address(pool)), 990 ether, "pool inventory untouched");
        assertEq(nft.ownerOf(7), buyer, "NFT delivered");
    }
}
