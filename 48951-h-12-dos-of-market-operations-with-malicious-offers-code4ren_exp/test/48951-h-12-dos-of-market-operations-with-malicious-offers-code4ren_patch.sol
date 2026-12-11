// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RubiconMarket.offer() rejects an
// offer whose owner or recipient is address(0), the audit's first mitigation step. Everything
// else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/48951-h-12-dos-of-market-operations-with-malicious-offers-code4ren.sol";

// Patch verification for finding 48951 (Rubicon H-12, DoS of buyAllAmount via an unfillable offer).
// The control (the DoS works on the original code) is the PoC's own test,
// test/48951-h-12-dos-of-market-operations-with-malicious-offers-code4ren_exp.sol.
//
// Run offline: forge test --offline -vv
contract RubiconZeroRecipientPatchTest is Test {
    /// Same attack, patched market: the zero-owner/zero-recipient offer the Exploit posts while
    /// it sets up is rejected, so the Exploit cannot be deployed and the book never holds it.
    function test_patched_exploitBlocked() public {
        vm.expectRevert(bytes("zero owner/recipient"));
        new Exploit();
    }

    /// The same setup step by step: the attacker's unfillable best-priced offer is rejected
    /// (its 1e18 BUY stays with the attacker), the honest offer becomes the best, and the
    /// victim's buyAllAmount fills from it.
    function test_patched_victimBuyFillsFromHonestOffer() public {
        MockERC20 payToken = new MockERC20("Pay", "PAY");
        MockERC20 buyToken = new MockERC20("Buy", "BUY");
        RubiconMarket market = new RubiconMarket();
        Victim victim = new Victim(market, payToken, buyToken);

        address attacker = makeAddr("attacker");
        buyToken.mint(attacker, 1e18);
        vm.startPrank(attacker);
        buyToken.approve(address(market), 1e18);
        vm.expectRevert(bytes("zero owner/recipient"));
        market.offer(1e18, address(buyToken), 1, address(payToken), address(0), address(0));
        vm.stopPrank();
        assertEq(buyToken.balanceOf(attacker), 1e18, "rejected offer escrowed nothing");

        address maker = makeAddr("maker");
        buyToken.mint(maker, 50e18);
        vm.startPrank(maker);
        buyToken.approve(address(market), 50e18);
        uint256 id = market.offer(50e18, address(buyToken), 50e18, address(payToken), maker, maker);
        vm.stopPrank();
        assertEq(market.getBestOffer(address(buyToken), address(payToken)), id, "honest offer is best");

        payToken.mint(address(victim), 100e18);
        assertTrue(victim.tryBuy(10e18), "buyAllAmount works");
        assertEq(buyToken.balanceOf(address(victim)), 10e18, "victim bought 10 BUY");
        assertEq(payToken.balanceOf(address(victim)), 90e18, "victim paid 10 PAY");
        assertEq(payToken.balanceOf(maker), 10e18, "maker's recipient paid");
    }
}
