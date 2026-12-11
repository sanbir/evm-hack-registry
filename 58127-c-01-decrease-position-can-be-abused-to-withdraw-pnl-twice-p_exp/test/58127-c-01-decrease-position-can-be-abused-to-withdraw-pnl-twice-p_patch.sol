// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// DecreasePositionSizeUtils.prepareCallbackValues subtracts the trade's
// realizedPnlCollateral from existingPnlCollateral (the audit's recommendation), and
// the decrease consumes the closed slice's share of the realized PnL so later partial
// decreases do not subtract it again. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/58127-c-01-decrease-position-can-be-abused-to-withdraw-pnl-twice-p.sol";

// Patch verification for finding 58127 (Gains Network gTrade C-01: decrease position
// withdraws already-realized PnL twice). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/58127-c-01-decrease-position-can-be-abused-to-withdraw-pnl-twice-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58127PatchTest is Test {
    uint120 internal constant COLLATERAL = 100e18;
    uint24 internal constant LEVERAGE = 5000; // 5x
    uint64 internal constant OPEN_PRICE = 1000e10;
    uint64 internal constant CURRENT_PRICE = 1200e10; // +20% -> +100% PnL at 5x
    int256 internal constant REALIZED_PNL = 50e18;
    uint256 internal constant OTHER_LIQUIDITY = 1000e18;

    function _answer() internal pure returns (ITradingCallbacks.AggregatorAnswer memory) {
        return ITradingCallbacks.AggregatorAnswer({orderId: 1, current: CURRENT_PRICE, price: CURRENT_PRICE});
    }

    function _partial(address user, uint120 collateral) internal pure returns (ITradingStorage.Trade memory p) {
        p.user = user;
        p.index = 1;
        p.collateralAmount = collateral;
        p.leverage = 0;
    }

    function _setUpDiamond(int256 realized) internal returns (MiniToken token, GNSDiamond diamond) {
        token = new MiniToken();
        diamond = new GNSDiamond(token, false); // the verbatim path, now patched
        token.mint(address(diamond), OTHER_LIQUIDITY);
        token.mint(address(this), COLLATERAL);
        token.approve(address(diamond), type(uint256).max);
        diamond.openTrade(address(this), 1, COLLATERAL, LEVERAGE, OPEN_PRICE, true, realized);
    }

    /// Same attack, patched diamond: the full decrease pays only collateral + the PnL not
    /// yet realized (150e18), so the Exploit's own harm check fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        GNSDiamond vuln = e.vuln();

        vm.expectRevert(bytes("buggy payout mismatch"));
        e.run();

        // The whole run is rolled back: nothing left the diamond.
        assertEq(token.balanceOf(address(vuln)), 0, "nothing paid out of the diamond");
        assertEq(token.balanceOf(address(e)), 0, "attacker holds nothing");
        assertEq(e.profit(), 0, "no profit recorded");

        // The attack's core step, replayed outside the Exploit's require()s against the
        // patched diamond: the position that already realized 50e18 is fully decreased.
        (MiniToken t, GNSDiamond d) = _setUpDiamond(REALIZED_PNL);
        uint256 reserveBefore = t.balanceOf(address(d));
        int256 sent = d.executeDecreasePositionSizeMarket(_partial(address(this), COLLATERAL), _answer());
        emit log_named_int("patched payout", sent);
        assertEq(sent, 150e18, "collateral + only the unrealized 50e18 of PnL");
        assertEq(t.balanceOf(address(this)), 150e18, "trader receives 150e18, not 200e18");
        assertEq(reserveBefore - t.balanceOf(address(d)), 150e18, "reserve drained by 150e18 only");
        assertEq(t.balanceOf(address(d)), OTHER_LIQUIDITY - 50e18, "other traders' collateral pays only the real PnL");
    }

    /// Honest flow: a position with no realized PnL still gets its full PnL (200e18).
    function test_patched_fullCloseWithoutRealizedPnlPaysFullPnl() public {
        (MiniToken t, GNSDiamond d) = _setUpDiamond(0);
        int256 sent = d.executeDecreasePositionSizeMarket(_partial(address(this), COLLATERAL), _answer());
        assertEq(sent, 200e18, "100e18 collateral + 100e18 PnL");
        assertEq(t.balanceOf(address(this)), 200e18, "trader paid in full");
        ITradingStorage.Trade memory tr = d.getTrade(address(this), 1);
        assertEq(tr.collateralAmount, 0, "position closed");
    }

    /// Honest flow: closing in two halves pays the same total as one full close, and the
    /// realized PnL is consumed proportionally (not subtracted twice).
    function test_patched_twoPartialDecreasesPayCorrectTotal() public {
        (MiniToken t, GNSDiamond d) = _setUpDiamond(REALIZED_PNL);

        int256 first = d.executeDecreasePositionSizeMarket(_partial(address(this), COLLATERAL / 2), _answer());
        assertEq(first, 75e18, "50e18 collateral + half of the 50e18 unrealized PnL");
        ITradingStorage.Trade memory tr = d.getTrade(address(this), 1);
        assertEq(tr.collateralAmount, COLLATERAL / 2, "half the collateral left");
        assertEq(tr.realizedPnlCollateral, 25e18, "half the realized PnL left with the remaining half");

        int256 second = d.executeDecreasePositionSizeMarket(_partial(address(this), COLLATERAL / 2), _answer());
        assertEq(second, 75e18, "second half pays the same");
        assertEq(t.balanceOf(address(this)), 150e18, "total equals a single full close");
        tr = d.getTrade(address(this), 1);
        assertEq(tr.collateralAmount, 0, "position closed");
        assertEq(tr.realizedPnlCollateral, 0, "realized PnL fully consumed");
    }
}
