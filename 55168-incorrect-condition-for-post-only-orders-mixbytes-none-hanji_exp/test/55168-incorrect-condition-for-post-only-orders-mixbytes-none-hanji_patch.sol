// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// Patched LOB.placeOrder: a post_only bid is rejected when price_id <= best ask.
// LOBFixed in this copy is unchanged. The control (the same call pays 100 ether
// on the original LOB) is test_postOnlyBidPaysAggressiveCommission in
// test/55168-incorrect-condition-for-post-only-orders-mixbytes-none-hanji_exp.sol.
import {Exploit, ERC20Mini, AskBook, LOB} from "../patch/src/test/55168-incorrect-condition-for-post-only-orders-mixbytes-none-hanji.sol";

contract PostOnlyFeePatchTest is Test {
    /// Same run() as the PoC. The bid at 90 is rejected: order id 0, no fee pulled.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        exp.run();

        assertEq(exp.orderId(), 0, "post_only bid must not match");
        assertEq(exp.feeCharged(), 0, "no aggressive commission");
        assertEq(exp.quote().balanceOf(address(exp.lob())), 0, "book pulled nothing");
        assertEq(exp.quote().balanceOf(address(exp)), 100 ether, "bidder keeps the 100 ether");
    }

    /// Orders the guard does not reject still pay 1% of a 10_000 ether notional.
    function test_patched_aggressiveFillStillCharges() public {
        ERC20Mini quote = new ERC20Mini("QUOTE");
        AskBook book = new AskBook();
        LOB lob = new LOB(book, quote);
        quote.mint(address(this), 300 ether);
        quote.approve(address(lob), type(uint256).max);

        uint64 aggressive = lob.placeOrder(90, 10_000, false);
        assertEq(aggressive, 1, "non-post_only order matches");
        assertEq(lob.feesTaken(), 100 ether, "aggressive commission is 100 ether");
        assertEq(quote.balanceOf(address(lob)), 100 ether, "fee pulled");

        uint64 atTouch = lob.placeOrder(100, 10_000, true);
        assertEq(atTouch, 0, "post_only at the best ask is rejected");
        assertEq(lob.feesTaken(), 100 ether, "rejected order adds no fee");

        uint64 above = lob.placeOrder(101, 10_000, true);
        assertEq(above, 1, "post_only above the best ask is not rejected");
        assertEq(lob.feesTaken(), 200 ether, "that fill pays another 100 ether");
        assertEq(quote.balanceOf(address(lob)), 200 ether, "second fee pulled");
        assertEq(quote.balanceOf(address(this)), 100 ether, "bidder keeps the unspent 100 ether");
    }
}
