// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LOB.placeOrder rejects a
// post_only bid when price_id <= askTree.best_offer(), as MixBytes recommended and as
// the live OnchainCLOB does. Everything else is byte-for-byte the vulnerable file,
// including LOBFixed, the Exploit, and the attack it runs.
import "../patch/src/test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres.sol";

// Patch verification for finding 53800 (inverted post_only comparison in LOB.placeOrder).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_exp.sol.
//
// Run offline: cd 53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_exp && forge test --offline -vv
contract PostOnlyFeePatchTest is Test {
    /// Same Exploit, patched LOB: the post_only bid at 90 is rejected, returns 0,
    /// and the 100 ether aggressive commission is never pulled.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        exp.run();

        assertEq(exp.orderId(), 0, "post_only bid must not match");
        assertEq(exp.feeCharged(), 0, "no aggressive commission");
        assertEq(exp.lob().feesTaken(), 0, "feesTaken stays 0");
        assertEq(exp.quote().balanceOf(address(exp.lob())), 0, "LOB pulled nothing");
        assertEq(exp.quote().balanceOf(address(exp)), 100 ether, "bidder keeps 100 ether");

        console2.log("orderId", exp.orderId());
        console2.log("feeCharged", exp.feeCharged());
        console2.log("bidder quote", exp.quote().balanceOf(address(exp)));
        console2.log("lob quote", exp.quote().balanceOf(address(exp.lob())));
    }

    /// The book still takes an aggressive (non-post_only) order and charges the 1% fee.
    function test_patched_aggressiveOrderStillPaysFee() public {
        ERC20Mini quote = new ERC20Mini("QUOTE");
        AskBook book = new AskBook();
        LOB lob = new LOB(book, quote);
        quote.mint(address(this), 100 ether);
        quote.approve(address(lob), type(uint256).max);

        uint64 id = lob.placeOrder(90, 10_000, false);

        assertEq(id, 1, "aggressive order matches");
        assertEq(lob.feesTaken(), 100 ether, "1% of 10_000 ether");
        assertEq(quote.balanceOf(address(lob)), 100 ether, "fee pulled");
        assertEq(quote.balanceOf(address(this)), 0, "bidder paid the fee");

        console2.log("aggressive fee", lob.feesTaken());
    }

    /// A post_only bid that the corrected check rejects leaves balances unchanged.
    function test_patched_postOnlyBidPaysNothing() public {
        ERC20Mini quote = new ERC20Mini("QUOTE");
        AskBook book = new AskBook();
        LOB lob = new LOB(book, quote);
        quote.mint(address(this), 100 ether);
        quote.approve(address(lob), type(uint256).max);

        uint64 id = lob.placeOrder(90, 10_000, true);

        assertEq(id, 0, "rejected");
        assertEq(lob.feesTaken(), 0, "no fee");
        assertEq(quote.balanceOf(address(this)), 100 ether, "bidder keeps quote");
        assertEq(quote.balanceOf(address(lob)), 0, "LOB empty");
    }
}
