// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
import {stdError} from "forge-std/StdError.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MarketController._executeTokenSwap
// pays the seller the full paymentAmount and leaves the buyer's trade fee as a separate
// transfer to the treasury, as Sherlock issue 60 recommends. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s.sol";

// Patch verification for finding 63700 (Index Fun: the seller pays the buyer's trade fee).
// The control (the seller receives 594 of 600 on the original code) is the PoC's own test,
// test/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63700PatchTest is Test {
    /// Same run, patched controller: the seller is paid the full 600, so the run's check that
    /// netPayment is the short 594 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash cash = e.cash();
        MarketController market = e.market();
        address seller = address(e.seller());
        address treasury = address(e.treasury());

        vm.expectRevert(bytes("net"));
        e.run();

        // Rolled back: the seller was never paid 594.
        assertEq(cash.balanceOf(seller), 0, "seller not short-paid");
        assertEq(cash.balanceOf(treasury), 0, "no fee moved");
        assertEq(market.netPayment(), 0, "no settlement stored");

        // The same swap the run performs (100 bps fee, 606 deposited, 1,000 tokens at 6,000),
        // settled on the patched controller: the seller gets the full price, the buyer pays the fee on top.
        market.configure(treasury, seller);
        cash.mint(address(market), 606 ether);
        market._executeTokenSwap(address(this), 1_000 ether, 6_000);

        assertEq(market.paymentAmount(), 600 ether, "payment 600");
        assertEq(market.tradeFee(), 6 ether, "fee 6");
        assertEq(market.netPayment(), 600 ether, "net is the full price");
        assertEq(cash.balanceOf(seller), 600 ether, "seller receives 600");
        assertEq(cash.balanceOf(treasury), 6 ether, "treasury receives 6");
        assertEq(cash.balanceOf(address(market)), 0, "buyer's 606 fully spent");
        assertEq(market.fairSeller(), cash.balanceOf(seller), "seller paid what was listed");
        console2.log("patched seller balance", cash.balanceOf(seller));
        console2.log("patched treasury balance", cash.balanceOf(treasury));
    }

    /// Honest swaps on the patched controller: for any fill and price the seller receives
    /// exactly paymentAmount, the treasury receives the fee, and the buyer is debited
    /// paymentAmount + fee (the JIT minting order).
    function test_patched_swapPaysSellerFullPriceAndChargesFeeOnTop() public {
        _swapAndCheck(1_000 ether, 6_000, 600 ether, 6 ether);
        _swapAndCheck(2_500 ether, 4_000, 1_000 ether, 10 ether);
        _swapAndCheck(1 ether, 10_000, 1 ether, 0.01 ether);
    }

    /// The buyer now has to cover the fee: a deposit of only the price (600) is not enough
    /// for a 600 swap with a 6 fee, so the settlement reverts instead of short-paying the seller.
    function test_patched_buyerMustCoverFeeOnTop() public {
        (Cash cash, MarketController market, address seller,) = _deploy();
        cash.mint(address(market), 600 ether);
        vm.expectRevert(stdError.arithmeticError);
        market._executeTokenSwap(address(this), 1_000 ether, 6_000);
        assertEq(cash.balanceOf(seller), 0, "seller is never paid less than the price");
    }

    function _deploy() internal returns (Cash cash, MarketController market, address seller, address treasury) {
        cash = new Cash();
        treasury = address(new Treasury());
        seller = address(new Seller());
        market = new MarketController(cash);
        market.configure(treasury, seller);
    }

    function _swapAndCheck(uint256 fill, uint256 price, uint256 payment, uint256 fee) internal {
        (Cash cash, MarketController market, address seller, address treasury) = _deploy();
        cash.mint(address(market), payment + fee);
        market._executeTokenSwap(address(this), fill, price);
        assertEq(market.paymentAmount(), payment, "payment");
        assertEq(market.tradeFee(), fee, "fee");
        assertEq(market.netPayment(), payment, "net = payment");
        assertEq(cash.balanceOf(seller), payment, "seller gets the full price");
        assertEq(cash.balanceOf(treasury), fee, "treasury gets the fee");
        assertEq(cash.balanceOf(address(market)), 0, "buyer debited payment + fee");
        assertEq(market.fairBuyerCost(), payment + fee, "buyer cost = payment + fee");
    }
}
