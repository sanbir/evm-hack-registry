// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _transferShortRecord
// sets short.tokenId = 0 before deleteShortRecord, the assignment Ditto shipped in
// LibSRUtil.transferShortRecord. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/27455-previous-nft-owner-can-burn-nft-from-the-new-owner-codehawks.sol";

// Patch verification for finding 27455 (previous NFT owner burns the buyer's short NFT).
// The control (the burn succeeds on the original code) is the PoC's own test,
// test/27455-previous-nft-owner-can-burn-nft-from-the-new-owner-codehawks_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27455PatchTest is Test {
    /// Same run, patched market: the transfer clears tokenId, so the exploit's check
    /// that the revived short still stores the sold id fails and the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PaymentToken pay = e.pay();
        ShortRecordNFT market = e.market();
        EscrowBuyer buyer = e.buyer();

        vm.expectRevert(bytes("revived short lost the sold tokenId"));
        e.run();

        assertEq(pay.balanceOf(address(e)), 0, "seller kept the 1 dUSD");
        assertEq(pay.balanceOf(address(buyer)), 0, "buyer balance drifted");
        assertEq(pay.totalSupply(), 0, "dUSD was minted");
        assertEq(e.paymentKept(), 0, "paymentKept set");
        assertEq(e.staleTokenStillSet(), 0, "stale token recorded");
        assertEq(e.stranded(), 0, "stranded collateral recorded");
        assertEq(e.soldTokenId(), 0, "sold id recorded");
        assertEq(buyer.tokenId(), 0, "escrow noted a token");
        assertEq(buyer.spent(), 0, "escrow recorded a payment");
        assertFalse(buyer.canClaim(), "escrow can claim after the reverted run");

        vm.expectRevert(abi.encodeWithSelector(Errors.ERC721NonexistentToken.selector, uint256(1)));
        market.ownerOf(1);

        console2.log("patched run reverted; seller dUSD");
        console2.log(pay.balanceOf(address(e)));
    }

    /// The sale still transfers the NFT. After the id is cleared, a fill and a combine
    /// do not burn it, a direct burn reverts, and the escrow releases the 2 ether.
    function test_patched_buyerKeepsNftAndCanClaim() public {
        PaymentToken pay = new PaymentToken();
        ShortRecordNFT market = new ShortRecordNFT();
        EscrowBuyer buyer = new EscrowBuyer(pay, market);

        uint8 stale = market.openPartialShort(ASSET, COLLATERAL, DEBT);
        uint256 sold = market.mintNFT(ASSET, stale);
        assertEq(sold, 1, "sold token id");

        pay.mint(address(buyer), PRICE);
        buyer.fundAndPay(address(this), PRICE);
        assertEq(pay.balanceOf(address(this)), PRICE, "payment not received");

        market.transferFrom(address(this), address(buyer), sold);
        buyer.noteToken(sold);

        assertEq(market.ownerOf(sold), address(buyer), "buyer did not receive the nft");
        assertEq(market.tokenIdOf(ASSET, address(this), stale), 0, "tokenId was not cleared on transfer");
        assertEq(market.collateralOf(ASSET, address(buyer), 2), COLLATERAL, "buyer collateral missing");

        vm.expectRevert(Errors.NotMinted.selector);
        market.burnShortNft(ASSET, stale);
        assertEq(market.ownerOf(sold), address(buyer), "direct burn succeeded after transfer");

        market.fillRemaining(ASSET, stale, COLLATERAL, DEBT);
        assertEq(market.tokenIdOf(ASSET, address(this), stale), 0, "fill restored the sold tokenId");
        assertEq(market.collateralOf(ASSET, address(this), stale), COLLATERAL, "revived collateral");

        uint8 second = market.openFilledShort(ASSET, 1 ether, 1 ether);
        uint256 secondNft = market.mintNFT(ASSET, second);
        market.combineShorts(ASSET, second, stale);

        assertEq(market.ownerOf(sold), address(buyer), "combine burned the buyer nft");
        assertEq(market.ownerOf(secondNft), address(this), "seller second nft was burned");
        assertEq(market.tokenIdOf(ASSET, address(this), stale), 0, "stale id came back");
        assertEq(uint256(market.collateralOf(ASSET, address(this), second)), 3 ether, "shorts were not merged");
        assertTrue(buyer.canClaim(), "buyer cannot redeem");
        uint88 got = buyer.claim();
        assertEq(got, COLLATERAL, "buyer did not recover 2 ether collateral");
        assertEq(market.collateralOf(ASSET, address(buyer), 2), 0, "collateral still stranded");
        assertEq(pay.balanceOf(address(buyer)), 0, "buyer was refunded the sale");
        assertEq(pay.balanceOf(address(this)), PRICE, "seller was not paid for a real sale");
        assertEq(market.ownerOf(sold), address(buyer), "claim changed the owner");

        console2.log("buyer claimed collateral");
        console2.log(got);
        console2.log("seller dUSD");
        console2.log(pay.balanceOf(address(this)));
    }

    /// combineShorts still burns an NFT the caller actually holds, and merges that short.
    function test_patched_ownerCombineBurnsOnlyItsOwnNft() public {
        ShortRecordNFT market = new ShortRecordNFT();
        uint8 first = market.openFilledShort(ASSET, COLLATERAL, DEBT);
        uint256 nft1 = market.mintNFT(ASSET, first);
        uint8 second = market.openFilledShort(ASSET, 1 ether, 1 ether);
        uint256 nft2 = market.mintNFT(ASSET, second);
        assertEq(nft1, 1, "first nft");
        assertEq(nft2, 2, "second nft");

        market.combineShorts(ASSET, first, second);

        assertEq(market.ownerOf(nft1), address(this), "keeper nft burned");
        assertEq(market.tokenIdOf(ASSET, address(this), first), uint40(nft1), "keeper tokenId cleared");
        assertEq(uint256(market.collateralOf(ASSET, address(this), first)), 3 ether, "collateral not merged");
        vm.expectRevert(abi.encodeWithSelector(Errors.ERC721NonexistentToken.selector, nft2));
        market.ownerOf(nft2);
    }
}
