// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PositionBook.increasePosition
// passes `existingTrade.maxLiqSpreadP != 0` instead of a hardcoded `true` as the half-spread
// and half-impact flags, so a pre-v9.2 trade pays the full spread and price impact on an
// increase, as gTrade v9.2.1 does. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/58121-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud.sol";

// Patch verification for finding 58121 (gTrade H-01, half charge on a pre-v9.2 increase).
// The control (the trader pays 250 DAI instead of 500 on the original code) is the PoC's
// own test, test/58121-h-01-inconsistent-spread-and-price-impact-charges-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58121PatchTest is Test {
    uint256 internal constant NOTIONAL = 100_000e18;

    /// Same run, patched book: the pre-v9.2 increase is charged the full 500 DAI. The run's
    /// 750 DAI budget was sized for the 250 DAI half charge plus the 500 DAI control charge,
    /// so the control's transferFrom underflows and the whole run reverts. The underpayment
    /// itself is gone: replaying the same increase on its own pulls 500 DAI.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PositionBook book = e.book();
        Dai dai = e.dai();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Rolled back: no half charge was booked anywhere.
        assertEq(book.feesCollected(), 0, "no underpaid fee booked");
        assertEq(dai.balanceOf(address(book)), 0, "book holds no half charge");
        assertEq(e.paidWrong(), 0, "no 250 DAI payment recorded");

        // The same pre-v9.2 increase, funded on its own, now pays spread plus impact in full.
        PositionBook.Trade memory legacy = PositionBook.Trade({
            user: address(this), index: 0, long: true, pairIndex: 0, maxLiqSpreadP: 0
        });
        dai.mint(address(this), 500e18);
        dai.approve(address(book), type(uint256).max);
        uint256 fee = book.increasePosition(legacy, NOTIONAL);
        assertEq(fee, 500e18, "full 200 DAI spread + 300 DAI impact");
        assertEq(book.feesCollected(), 500e18, "protocol collects the full charge");
        (,, uint256 closeFee) = book.getTradeClosingPriceImpact(legacy, 10_000, NOTIONAL);
        assertEq(closeFee, 0, "pre-v9.2 close still charges nothing: it paid in full on the increase");
        console2.log("patched pre-v9.2 increase fee (DAI wei)");
        console2.log(fee);
    }

    /// A v9.2+ trade (maxLiqSpreadP != 0) is unchanged: half the spread and half the impact
    /// on the increase (250 DAI), with the other side charged on close.
    function test_patched_v92TradeStillPaysHalfOnIncrease() public {
        Dai dai = new Dai();
        PositionBook book = new PositionBook(dai);
        dai.mint(address(this), 1_250e18);
        dai.approve(address(book), type(uint256).max);

        PositionBook.Trade memory modern = PositionBook.Trade({
            user: address(this), index: 1, long: true, pairIndex: 0, maxLiqSpreadP: 1
        });
        uint256 fee = book.increasePosition(modern, NOTIONAL);
        assertEq(fee, 250e18, "v9.2+ increase: 100 DAI half spread + 150 DAI half impact");
        (,, uint256 closeFee) = book.getTradeClosingPriceImpact(modern, 10_000, NOTIONAL);
        assertGt(closeFee, 0, "v9.2+ close charges its side");

        // A pre-v9.2 increase on the patched book matches the full-rate control path.
        PositionBook.Trade memory legacy = PositionBook.Trade({
            user: address(this), index: 0, long: true, pairIndex: 0, maxLiqSpreadP: 0
        });
        uint256 legacyFee = book.increasePosition(legacy, NOTIONAL);
        uint256 controlFee = book.increasePositionFull(legacy, NOTIONAL);
        assertEq(legacyFee, 500e18, "pre-v9.2 increase pays in full");
        assertEq(legacyFee, controlFee, "same as the full-rate control");
        assertEq(book.feesCollected(), 1_250e18, "250 + 500 + 500 collected");
        assertEq(dai.balanceOf(address(this)), 0, "trader paid exactly that");
    }
}
