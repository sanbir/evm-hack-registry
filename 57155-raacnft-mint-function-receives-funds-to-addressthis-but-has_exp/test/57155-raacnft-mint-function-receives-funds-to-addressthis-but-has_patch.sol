// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RAACNFT.mint pulls only the
// house price, straight to RAAC_RECEIVER, instead of pulling the whole payment to
// address(this) and refunding the excess. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has.sol";

// Patch verification for finding 57155 (RAACNFT.mint locks the price in the NFT contract).
// The control (the price is locked on the original code) is the PoC's own test,
// test/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57155PatchTest is Test {
    /// Same run, patched NFT: the price goes to the receiver, so the NFT holds nothing and
    /// the run's own check that 5 crvUSD is locked (`require(locked == 5 ether, "locked")`)
    /// reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        RAACNFT nft = e.nft();
        address receiver = nft.RAAC_RECEIVER();

        vm.expectRevert(bytes("locked"));
        e.run();

        // Nothing is stuck on the NFT; the buyer's 7 crvUSD are untouched by the reverted run.
        assertEq(token.balanceOf(address(nft)), 0, "nothing locked on the NFT");
        assertEq(token.balanceOf(address(e)), 7 ether, "buyer keeps its 7 crvUSD");
        assertEq(token.balanceOf(receiver), 0, "receiver untouched by the reverted run");
    }

    /// The same mint as the PoC (house 2 at 5 crvUSD, buyer allows up to 7) by an honest
    /// buyer: the NFT is minted, the receiver gets exactly the price, the buyer keeps the
    /// 2 crvUSD it did not need to pay, and the NFT contract holds nothing.
    function test_patched_mintForwardsPriceToReceiver() public {
        Token token = new Token();
        HousePrices oracle = new HousePrices();
        RAACNFT nft = new RAACNFT(token, oracle);
        address receiver = nft.RAAC_RECEIVER();
        address buyer = makeAddr("buyer");

        oracle.setHousePrice(2, 5 ether);
        token.mint(buyer, 7 ether);
        vm.startPrank(buyer);
        token.approve(address(nft), 7 ether);
        nft.mint(2, 7 ether);
        vm.stopPrank();

        assertEq(nft.ownerOf(2), buyer, "minted to the buyer");
        assertEq(token.balanceOf(receiver), 5 ether, "receiver got the price");
        assertEq(token.balanceOf(address(nft)), 0, "nothing locked on the NFT");
        assertEq(token.balanceOf(buyer), 2 ether, "buyer keeps the 2 it did not pay");
        assertEq(token.allowance(buyer, address(nft)), 2 ether, "only the price was spent");

        // Exact payment works too, and a second house accumulates at the receiver, not the NFT.
        oracle.setHousePrice(3, 2 ether);
        vm.prank(buyer);
        nft.mint(3, 2 ether);
        assertEq(nft.ownerOf(3), buyer, "second house minted");
        assertEq(token.balanceOf(receiver), 7 ether, "receiver holds both prices");
        assertEq(token.balanceOf(address(nft)), 0, "NFT still holds nothing");
        assertEq(token.balanceOf(buyer), 0, "buyer paid exactly 5 + 2");
    }

    /// The existing checks still hold: an unpriced house and an amount below the price revert.
    function test_patched_mintChecksUnchanged() public {
        Token token = new Token();
        HousePrices oracle = new HousePrices();
        RAACNFT nft = new RAACNFT(token, oracle);
        token.mint(address(this), 7 ether);
        token.approve(address(nft), 7 ether);

        vm.expectRevert(RAACNFT.RAACNFT__HousePrice.selector);
        nft.mint(2, 7 ether);

        oracle.setHousePrice(2, 5 ether);
        vm.expectRevert(RAACNFT.RAACNFT__InsufficientFundsMint.selector);
        nft.mint(2, 4 ether);

        assertEq(token.balanceOf(address(this)), 7 ether, "nothing taken");
        assertEq(nft.ownerOf(2), address(0), "nothing minted");
    }
}
