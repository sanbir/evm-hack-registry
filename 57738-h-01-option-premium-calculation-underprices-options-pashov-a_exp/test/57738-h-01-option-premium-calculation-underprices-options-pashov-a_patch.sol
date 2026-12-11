// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Strategy._calculatePremium
// prices optionPrices with _computeMaturityDate(period) - block.timestamp instead of the
// raw input period, as the Pashov recommendation asks. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    Prem,
    BlackScholes,
    Seller,
    Strategy,
    StrategyFixed
} from "../patch/src/test/57738-h-01-option-premium-calculation-underprices-options-pashov-a.sol";

// Patch verification for finding 57738 (Hyperhyper H-01, premium priced on the input period).
// The control (the buyer underpays on the original code) is the PoC's own test,
// test/57738-h-01-option-premium-calculation-underprices-options-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57738PatchTest is Test {
    uint256 internal constant NOTIONAL = 365 ether;
    uint256 internal constant PERIOD = 7 days;

    /// Same run, patched Strategy: buy charges the fair premium for the rounded maturity,
    /// so the exploit's check that it was charged the 7-day premium fails and the whole
    /// run is rolled back. Nobody is short.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Prem prem = e.prem();
        Strategy strategy = e.strategy();
        address seller = address(e.seller());

        uint256 duration = strategy.actualDuration(PERIOD);
        assertGt(duration, PERIOD, "maturity is rounded up past the input period");

        vm.expectRevert(bytes("charged is the 7-day premium"));
        e.run();

        // Rolled back: both reserves keep their 1000 PREM, no discount kept.
        assertEq(prem.balanceOf(address(e)), 1000 ether, "buyer kept no discount");
        assertEq(prem.balanceOf(seller), 1000 ether, "seller is not short");
        assertEq(e.sellerShort(), 0, "no short recorded");
        assertEq(strategy.charged(), 0, "no purchase stored");

        // The patched quote for the same 7-day input is the fair premium for the maturity.
        uint256 quote = strategy._calculatePremium(NOTIONAL, PERIOD);
        uint256 fair = NOTIONAL * duration / 365 days;
        assertEq(quote, fair, "quote prices the rounded maturity");
        assertGt(quote, 7 ether, "more than the 7-day premium");
        console2.log("patched 7-day quote (wei)");
        console2.log(quote);
        console2.log("actual duration (s)");
        console2.log(duration);
    }

    /// An honest buyer through the patched Strategy pays exactly the fair premium: the
    /// seller's hedge equals what it received, both balances are unchanged after the round
    /// trip, and the quote matches the audit's fixed reference (StrategyFixed).
    function test_patched_buyChargesFairPremium() public {
        Prem prem = new Prem();
        BlackScholes bs = new BlackScholes();
        Seller seller = new Seller();
        Strategy strategy = new Strategy(prem, bs, address(seller));
        StrategyFixed reference_ = new StrategyFixed(prem, bs, address(seller));
        prem.mint(address(this), 1000 ether);
        prem.mint(address(seller), 1000 ether);
        prem.approve(address(strategy), type(uint256).max);
        seller.approve(prem, address(strategy), type(uint256).max);

        uint256 fair = bs.optionPrices(strategy.actualDuration(PERIOD), NOTIONAL);
        uint256 charged = strategy.buy(NOTIONAL, PERIOD);
        assertEq(charged, fair, "charged the fair premium");
        assertEq(strategy.charged(), strategy.fair(), "charged == fair");
        assertEq(prem.balanceOf(address(this)), 1000 ether, "buyer paid the fair premium");
        assertEq(prem.balanceOf(address(seller)), 1000 ether, "seller is not short");

        // Same quote as the audit's fixed control for every period tried.
        uint256[4] memory periods = [uint256(1 days), 7 days, 30 days, 90 days];
        for (uint256 i; i < periods.length; i++) {
            uint256 dur = reference_.actualDuration(periods[i]);
            assertEq(strategy._calculatePremium(NOTIONAL, periods[i]), bs.optionPrices(dur, NOTIONAL), "matches fixed");
        }
    }

    /// When the input period already ends on the last second of a day, nothing is rounded
    /// and the patched quote equals the plain period quote: 7 ether for 7 days on 365 ether.
    function test_patched_noRoundingChargesPeriodQuote() public {
        Prem prem = new Prem();
        BlackScholes bs = new BlackScholes();
        Seller seller = new Seller();
        Strategy strategy = new Strategy(prem, bs, address(seller));

        // Pick a timestamp so that now + 7 days is 23:59:59 of a day.
        uint256 t = 20_000 days + 1 days - 1;
        vm.warp(t);
        assertEq(strategy.actualDuration(PERIOD), PERIOD, "no round-up");
        assertEq(strategy._calculatePremium(NOTIONAL, PERIOD), 7 ether, "7-day quote");
    }
}
