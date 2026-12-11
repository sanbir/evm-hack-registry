// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): prepareCallbackValues
// charges half spread + price impact on a position-size increase only for a trade
// opened after v9.2 (maxLiqSpreadP != 0); a pre-v9.2 trade, whose close charges
// nothing, pays the full 100% on the increase. This is the rule Gains Network
// shipped in v9.2.1. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud.sol";

// Patch verification for finding 40188 (Gains Network H-01, inconsistent spread and
// price impact charges). The control (the shortfall happens on the original code) is
// the PoC's own test,
// test/40188-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40188PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant MARKET_PRICE = 1000e10; // $1000 at P_10
    uint256 internal constant SPREAD_P = 1e10; // 1% combined spread + price impact
    uint256 internal constant COLLATERAL = 1000e18;
    uint24 internal constant LEVERAGE = 10_000; // 10x at 1e3 precision

    function _trade(uint32 index) internal view returns (ITradingStorage.Trade memory t) {
        t.user = address(this);
        t.index = index;
        t.long = true;
        t.collateralAmount = COLLATERAL;
        t.leverage = LEVERAGE;
    }

    function _answer() internal pure returns (ITradingCallbacks.AggregatorAnswer memory) {
        return ITradingCallbacks.AggregatorAnswer({price: MARKET_PRICE, spreadP: SPREAD_P});
    }

    function _newMarket() internal returns (MiniToken dai, GNSTrading mgr) {
        dai = new MiniToken("Gains DAI", "DAI");
        mgr = new GNSTrading(address(dai));
        dai.mint(address(this), 1_000e18);
        dai.approve(address(mgr), type(uint256).max);
    }

    /// Same run, patched protocol: the pre-v9.2 increase is charged the full 100e18, so
    /// the exploit's check that it paid only half fails and no shortfall is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GNSTrading mgr = e.mgr();
        MiniToken dai = e.collateral();

        vm.expectRevert(bytes("increase must charge only HALF (bug)"));
        e.run();

        // The run was rolled back: nothing marked at the sink, no half-charge booked.
        assertEq(e.marker().balanceOf(SINK), 0, "no shortfall at sink");
        assertEq(e.avoided(), 0, "nothing avoided");
        assertEq(mgr.spreadPool(), 0, "run rolled back");
        assertEq(dai.balanceOf(address(e)), 1_000e18, "trader balance unchanged");

        // The same pre-v9.2 increase + close, done directly: the protocol now collects
        // the full 100e18 (all on the increase, 0 on the close), not 50e18.
        (MiniToken dai2, GNSTrading mgr2) = _newMarket();
        mgr2.setLiquidationParams(address(this), 0, 0); // opened before v9.2
        uint256 inc = mgr2.increasePositionSize(_trade(0), _trade(0), _answer());
        uint256 cls = mgr2.closeTrade(_trade(0), MARKET_PRICE);
        emit log_named_uint("pre-v9.2 increase charge (patched)", inc);
        emit log_named_uint("pre-v9.2 close charge (patched)", cls);
        assertEq(inc, 100e18, "pre-v9.2 increase pays full spread");
        assertEq(cls, 0, "pre-v9.2 close still pays nothing");
        assertEq(mgr2.spreadPool(), 100e18, "protocol collects the full 100e18");
        assertEq(dai2.balanceOf(address(mgr2)), 100e18, "collateral custodied");
    }

    /// A trade opened after v9.2 is unchanged: half on the increase, half on the close,
    /// 100e18 in total - the same total the pre-v9.2 trade now pays.
    function test_patched_postV92TradePaysHalfOnIncreaseAndClose() public {
        (MiniToken dai, GNSTrading mgr) = _newMarket();
        mgr.setLiquidationParams(address(this), 1, 100); // opened after v9.2
        uint256 inc = mgr.increasePositionSize(_trade(1), _trade(1), _answer());
        uint256 cls = mgr.closeTrade(_trade(1), MARKET_PRICE);
        emit log_named_uint("post-v9.2 increase charge", inc);
        emit log_named_uint("post-v9.2 close charge", cls);
        assertEq(inc, 50e18, "post-v9.2 increase pays half");
        assertEq(cls, 50e18, "post-v9.2 close pays the other half");
        assertEq(mgr.spreadPool(), 100e18, "full 100e18 collected");
        assertEq(dai.balanceOf(address(this)), 900e18, "trader paid 100e18");
    }
}
