// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PreMarkets.abortBidTaker
// computes depositAmount = stockInfo.points.mulDiv(preOfferInfo.amount, preOfferInfo.points, Floor),
// the finding's recommended order (the same formula createTaker uses to take the deposit).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/38067-formulaic-error-rounds-down-causing-total-loss-of-funds-for.sol";

// Patch verification for finding 38067 (Tadle abortBidTaker swaps numerator and denominator).
// The control (the refund rounds to zero on the original code) is the PoC's own test,
// test/38067-formulaic-error-rounds-down-causing-total-loss-of-funds-for_exp.sol.
//
// Run offline: forge test --offline -vv
contract AbortBidTakerRoundingPatchTest is Test {
    /// Same run, patched PreMarkets: abortBidTaker credits the taker's 0.5 token share,
    /// so run()'s check that the buggy path refunded zero fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PreMarkets pm = e.preMarkets();
        TokenManager tm = e.tokenManager();
        address token = address(e.token());
        address stock = e.stockAddr();
        address offer = e.offerAddr();

        vm.expectRevert(bytes("harm not demonstrated: buggy formula should round the refund to zero"));
        e.run();

        // The revert rolled the run back: the stock is still open, nothing credited yet.
        assertEq(tm.makerRefundBalance(address(e), token), 0, "rolled back");
        (,,, uint8 status) = pm.stockInfoMap(stock);
        assertEq(status, 0, "stock still open");

        // The same taker aborting the same stock through the patched abortBidTaker
        // gets its full pro-rata refund: 500 / 1000 points of a 1-token offer.
        vm.prank(address(e));
        pm.abortBidTaker(stock, offer);
        uint256 refund = tm.makerRefundBalance(address(e), token);
        assertEq(refund, 0.5 ether, "patched refund is the taker's share");
        assertEq(refund, e.EXPECTED_REFUND(), "matches the exploit's own expected refund");
        (,,, status) = pm.stockInfoMap(stock);
        assertEq(status, 1, "stock finished");
        console2.log("patched abortBidTaker refund (wei)");
        console2.log(refund);
    }

    /// The patched abortBidTaker refunds points * amount / totalPoints for other offer
    /// sizes and decimals (identical to the reference abortBidTakerFixed), and its
    /// access and status checks still hold.
    function test_patched_refundIsProRataAndChecksHold() public {
        MockToken token = new MockToken();
        TokenManager tm = new TokenManager();
        PreMarkets pm = new PreMarkets(tm, address(token));

        // 18-decimal offer: 300 of 1000 points of a 2.5-token offer -> 0.75 token.
        pm.setup(address(0x1001), address(0x2001), address(this), 300, 1000, 2.5 ether);
        pm.abortBidTaker(address(0x1001), address(0x2001));
        assertEq(tm.makerRefundBalance(address(this), address(token)), 0.75 ether, "18-dec share");

        // 6-decimal (USDC-like) offer: 1 of 3 points of 100 USDC -> 33.333333 USDC (floored).
        address alice = address(0xA11CE);
        pm.setup(address(0x1002), address(0x2002), alice, 1, 3, 100e6);
        vm.prank(alice);
        pm.abortBidTaker(address(0x1002), address(0x2002));
        assertEq(tm.makerRefundBalance(alice, address(token)), 33_333_333, "6-dec share, floored");

        // Same economics through the reference fixed function -> same refund.
        address bob = address(0xB0B);
        pm.setup(address(0x1003), address(0x2003), bob, 1, 3, 100e6);
        vm.prank(bob);
        pm.abortBidTakerFixed(address(0x1003), address(0x2003));
        assertEq(tm.makerRefundBalance(bob, address(token)), 33_333_333, "matches abortBidTakerFixed");

        // A taker who bought every point gets the whole offer amount back.
        address carol = address(0xCA201);
        pm.setup(address(0x1004), address(0x2004), carol, 1000, 1000, 1 ether);
        vm.prank(carol);
        pm.abortBidTaker(address(0x1004), address(0x2004));
        assertEq(tm.makerRefundBalance(carol, address(token)), 1 ether, "full share");

        // Checks unchanged: only the stock's authority, and only once.
        pm.setup(address(0x1005), address(0x2005), alice, 500, 1000, 1 ether);
        vm.prank(bob);
        vm.expectRevert(PreMarkets.Unauthorized.selector);
        pm.abortBidTaker(address(0x1005), address(0x2005));
        vm.prank(alice);
        vm.expectRevert(PreMarkets.InvalidStockStatus.selector);
        pm.abortBidTaker(address(0x1002), address(0x2002));
    }
}
