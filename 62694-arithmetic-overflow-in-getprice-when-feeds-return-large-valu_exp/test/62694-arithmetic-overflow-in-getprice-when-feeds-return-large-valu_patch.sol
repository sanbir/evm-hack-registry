// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The patched copy defines the same contract names as the original synthetic, so only it is
// imported here. The PoC's own test (62694-..._exp.sol) is the control on the original code.
import {
    Exploit,
    ChainlinkOracleComposite,
    ChainlinkOracleCompositeFixed,
    LendingMarket,
    MockAggregator,
    MiniToken,
    IAggregator,
    IPriceOracle
} from "../patch/src/test/62694-arithmetic-overflow-in-getprice-when-feeds-return-large-valu.sol";

contract GetPriceOverflowPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant COLLATERAL = 1000 ether;

    /// Same Exploit, same run(), against the patched ChainlinkOracleComposite.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run(); // completes; leaves the feed at the $1M answer

        // The $1M feed no longer bricks the oracle, so the dependent market is not frozen.
        assertFalse(e.buggyReverted(), "patched getPrice() must not revert on a large valid price");
        assertFalse(e.marketFrozen(), "dependent market must still price / liquidate");

        ChainlinkOracleComposite oracle = ChainlinkOracleComposite(e.oracleAddr());
        uint256 price = oracle.getPrice();
        // rate = 1e14 * 10^28 = 1e42; mulDiv(1e36, 1e42, 1e36) = 1e42.
        assertEq(price, 1e42, "patched oracle prices the $1M feed");
        assertEq(price, ChainlinkOracleCompositeFixed(e.fixedAddr()).getPrice(), "same as the reference fix");

        // The market can value (and so liquidate) the 1000e18 collateral again.
        LendingMarket market = LendingMarket(e.marketAddr());
        uint256 value = market.liquidate();
        assertEq(value, 1e42 * COLLATERAL / 1e36, "collateral is valued, not frozen");
        emit log_named_uint("patched getPrice() at $1M feed", price);
        emit log_named_uint("patched market collateral value", value);

        // Below-threshold behaviour is unchanged (the PoC's second control).
        assertEq(e.belowThresholdPrice(), 5e40, "below-threshold price unchanged");

        // The 1000e18 COLL stays in the market but is not frozen, so the patched probe
        // records nothing on the LOCKED-COLL marker (the vulnerable run records 1000e18).
        assertEq(MiniToken(e.markerAddr()).balanceOf(SINK), 0, "no collateral frozen");
        assertEq(e.lockedCollateral(), 0);
        assertEq(market.deposited(), COLLATERAL, "the deposit is still in the market");
    }

    /// Honest multi-feed composite: same results as the original formula where that one did
    /// not overflow, and finite, exact results where it did.
    function test_patched_compositePriceMatchesOriginalAndScales() public {
        // ETH/USD $3,000 (8 decimals) x a 1.05 rate feed (18 decimals).
        MockAggregator ethUsd = new MockAggregator(8, 3000e8);
        MockAggregator rateFeed = new MockAggregator(18, 1.05e18);
        IAggregator[] memory feeds = new IAggregator[](2);
        feeds[0] = IAggregator(address(ethUsd));
        feeds[1] = IAggregator(address(rateFeed));
        ChainlinkOracleComposite oracle = new ChainlinkOracleComposite(feeds);

        // Original formula: 1e36 * 3e39 / 1e36 = 3e39; 3e39 * 1.05e36 / 1e36 = 3.15e39.
        assertEq(oracle.getPrice(), 3.15e39, "small prices: identical to the original formula");

        // $1B per unit on the first feed: the old `compositePrice * rate` overflowed already
        // on the first iteration (1e36 * 1e45 > 2^256).
        ethUsd.setAnswer(1_000_000_000e8);
        // 1e45 * 1.05e36 / 1e36 = 1.05e45.
        assertEq(oracle.getPrice(), 1.05e45, "large prices: exact, no overflow");

        // Same input on a market: deposit and value collateral.
        MiniToken coll = new MiniToken("Collateral", "COLL");
        LendingMarket market = new LendingMarket(IPriceOracle(address(oracle)), coll);
        coll.mint(address(this), 10 ether);
        coll.approve(address(market), 10 ether);
        market.deposit(10 ether);
        assertEq(market.collateralValue(), 1.05e45 * 10 ether / 1e36, "market prices the large feed");
    }
}
