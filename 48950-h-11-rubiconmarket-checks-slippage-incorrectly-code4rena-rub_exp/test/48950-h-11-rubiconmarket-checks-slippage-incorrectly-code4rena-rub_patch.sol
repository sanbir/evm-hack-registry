// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RubiconMarket.sellAllAmount
// applies calcAmountAfterFee to fill_amt BEFORE the min_fill_amount check, as the
// Code4rena H-11 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the sell it performs.
import "../patch/src/test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.sol";

// Patch verification for finding 48950 (Code4rena 2023-04 Rubicon H-11: sellAllAmount
// checks slippage on the pre-fee amount). The control (the user gets less than
// min_fill_amount on the original code) is the PoC's own test,
// test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48950PatchTest is Test {
    /// Same sell, patched market: the post-fee fill (99e18) is below the user's
    /// min_fill_amount (100e18), so sellAllAmount reverts and the user keeps its tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 payToken = e.payToken();
        MockERC20 buyToken = e.buyToken();
        address taker = address(e.taker());
        address feeSink = address(e.feeSink());
        address market = address(e.market());

        vm.expectRevert(bytes("min_fill_amount isn't filled"));
        e.run();

        // The whole sell was rolled back: the user still holds its 100 PAY, got no BUY
        // below its floor, and no fee was skimmed.
        assertEq(payToken.balanceOf(taker), 100e18, "user keeps its pay tokens");
        assertEq(buyToken.balanceOf(taker), 0, "no under-floor fill delivered");
        assertEq(buyToken.balanceOf(feeSink), 0, "no fee skimmed");
        assertEq(buyToken.balanceOf(market), 100e18, "offer still escrowed");
        assertEq(e.market().getBestOffer(address(buyToken), address(payToken)), 1, "offer still live");
        console2.log("patched: post-fee fill would be", e.market().calcAmountAfterFee(100e18));
    }

    /// An honest seller whose floor is the real post-fee amount still trades: it gets
    /// exactly 99e18 BUY (min_fill_amount = 99e18 passes), the fee sink gets 1e18.
    function test_patched_sellAtPostFeeFloorFills() public {
        (RubiconMarket market, MockERC20 pay, MockERC20 buy, Taker taker, address sink) = _book();

        uint256 got = taker.sell(100e18, 99e18);

        assertEq(got, 99e18, "returned fill is post-fee");
        assertEq(buy.balanceOf(address(taker)), 99e18, "user received the post-fee amount");
        assertGe(buy.balanceOf(address(taker)), 99e18, "received >= min_fill_amount");
        assertEq(buy.balanceOf(sink), 1e18, "1% fee collected");
        assertEq(pay.balanceOf(address(taker)), 0, "all pay tokens sold");
        assertEq(pay.balanceOf(address(this)), 100e18, "maker was paid");
        assertEq(market.getBestOffer(address(buy), address(pay)), 0, "offer fully taken");
    }

    /// Partial fill: selling 50 PAY into the 100/100 offer returns 49.5 post-fee; a floor
    /// of 49.5 passes and a floor of 50 (the pre-fee amount) now reverts.
    function test_patched_partialFillChecksPostFee() public {
        (RubiconMarket market, MockERC20 pay, MockERC20 buy, Taker taker,) = _book();

        vm.expectRevert(bytes("min_fill_amount isn't filled"));
        taker.sell(50e18, 50e18);

        uint256 got = taker.sell(50e18, 49.5e18);
        assertEq(got, 49.5e18, "post-fee partial fill");
        assertEq(buy.balanceOf(address(taker)), 49.5e18, "user received the post-fee amount");
        assertEq(pay.balanceOf(address(taker)), 50e18, "half the pay tokens left");
        assertEq(market.getBestOffer(address(buy), address(pay)), 1, "offer still live");
    }

    /// A 100 BUY for 100 PAY offer made by this test, and a Taker holding 100 PAY.
    function _book()
        internal
        returns (RubiconMarket market, MockERC20 pay, MockERC20 buy, Taker taker, address sink)
    {
        pay = new MockERC20("Pay", "PAY");
        buy = new MockERC20("Buy", "BUY");
        sink = address(new FeeSink());
        market = new RubiconMarket(sink);
        taker = new Taker(market, pay, buy);

        buy.mint(address(this), 100e18);
        buy.approve(address(market), 100e18);
        market.offer(100e18, address(buy), 100e18, address(pay));
        pay.mint(address(taker), 100e18);
    }
}
