// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): V3Amo.unfarmBuyBurn
// quotes the burn from pool.spotPrice() and activeLiquidity, the quote-to-peg
// idea AXION shipped for Sherlock issue 114. Everything else is byte-for-byte
// the vulnerable file, including V3AmoFixed, Exploit, and the run it performs.
import "../patch/src/test/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo.sol";

// Patch verification for finding 43530 (V3 buyback sizes the burn from balances).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43530-h-1-boost-buyback-burns-incorrect-amount-of-liquidity-sherlo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43530PatchTest is Test {
    uint256 internal constant FAIR_BURN = 51316701949486201000;
    uint256 internal constant PEG_SPOT = 1000000000000000001;

    /// Same attack, patched AMO: the burn is the quote to peg, so the run's
    /// require(burned == 754.82..., "overburn") reverts and the 472 USD profit
    /// is never paid. Replaying the same steps without that check, selling
    /// 100 BOOST returns about 90 USD, not 562.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("overburn"));
        e.run();

        assertEq(e.usd().balanceOf(address(e)), 0, "run rolled back");
        assertEq(e.profit(), 0, "no profit booked");

        // Same seed, same out-of-range add, same public buyback, then the sale.
        // Fresh tokens: Boost/Usd mint only for the deployer, which is this test.
        Boost boost = new Boost();
        Usd usd = new Usd();
        Pool pool = new Pool(boost, usd);
        V3Amo amo = new V3Amo(boost, usd, pool);
        boost.mint(address(this), 1000 ether + 1000 ether + 100 ether);
        usd.mint(address(this), 900 ether);
        boost.approve(address(pool), type(uint256).max);
        usd.approve(address(pool), type(uint256).max);
        pool.seed(1000 ether, 900 ether);
        pool.addSideBoost(1000 ether);
        (uint256 burned, uint256 priceAfter) = amo.unfarmBuyBurn();
        assertEq(burned, FAIR_BURN, "quoted burn");
        assertEq(priceAfter, PEG_SPOT, "spot at peg");
        assertEq(pool.spotPrice(), PEG_SPOT, "pool spot");
        assertTrue(priceAfter < 2 ether, "spot not pushed through the peg");

        uint256 usdOut = pool.sellBoost(100 ether);
        usd.transfer(address(0x000000000000000000000000000000000000dEaD), 90 ether);
        uint256 profit = usd.balanceOf(address(this));
        assertEq(usdOut, 90000000000000000103, "sale near cost");
        assertEq(profit, 103, "no 472 USD profit");
        console2.log("patched burn", burned);
        console2.log("patched spot", priceAfter);
        console2.log("patched sale", usdOut);
        console2.log("patched profit", profit);
    }

    /// An honest buyback still works: with no out-of-range BOOST the same quote
    /// burns 51.316701949486201000, lands on the peg, and a later BOOST sale
    /// still pays USD out of the pool.
    function test_patched_buybackStillReachesPeg() public {
        Boost boost = new Boost();
        Usd usd = new Usd();
        Pool pool = new Pool(boost, usd);
        V3Amo amo = new V3Amo(boost, usd, pool);
        boost.mint(address(this), 1100 ether);
        usd.mint(address(this), 900 ether);
        boost.approve(address(pool), type(uint256).max);
        usd.approve(address(pool), type(uint256).max);
        pool.seed(1000 ether, 900 ether);

        (uint256 burned, uint256 priceAfter) = amo.unfarmBuyBurn();
        assertEq(burned, FAIR_BURN, "honest burn");
        assertEq(priceAfter, PEG_SPOT, "honest spot");
        assertEq(amo.lastLiquidity(), FAIR_BURN, "stored burn");
        assertEq(amo.lastPrice(), PEG_SPOT, "stored spot");

        uint256 usdOut = pool.sellBoost(100 ether);
        assertEq(usdOut, 90000000000000000103, "sale still works");
        assertTrue(pool.spotPrice() < PEG_SPOT, "sale moves spot");
        console2.log("honest burn", burned);
        console2.log("honest spot", priceAfter);
        console2.log("honest sale", usdOut);
    }
}
