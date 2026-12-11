// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PriceImpact.getTradeSkewPriceImpactP
// reads contractsVersion for every book. A pre-v10 close pays 0 skew, increasing a pre-v10
// trade pays the full skew, and v10+ trades keep the half-skew divider. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac.sol";

// Patch verification for finding 58129 (gTrade skew impact ignores the trade's contract version).
// The control (the v9 close is charged on the original code) is the PoC's own test,
// test/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58129PatchTest is Test {
    uint256 internal constant TRADE = 100_000e18;

    /// Same run, patched book: the v9 close returns impact 0 and takes no fill, so the
    /// exploit's check that half the skew was charged fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai dai = e.dai();
        PriceImpact book = e.book();

        vm.expectRevert(bytes("half skew was not charged"));
        e.run();

        assertEq(book.fillTaken(), 0, "book took no fill");
        assertEq(dai.balanceOf(address(book)), 0, "book holds no DAI");
        assertEq(e.impactVuln(), 0, "no impact recorded");
        assertEq(e.extraFill(), 0, "no extra fill recorded");

        // The same v9 long close of 100,000 USD, sent by a trader with DAI and an approval.
        dai.mint(address(this), 1_000e18);
        dai.approve(address(book), type(uint256).max);
        int256 impact = book.getTradeSkewPriceImpactP(0, 0, true, TRADE, false, 9);
        assertEq(impact, 0, "v9 close pays 0 skew");
        assertEq(book.fillTaken(), 0, "no fill taken");
        assertEq(dai.balanceOf(address(this)), 1_000e18, "trader keeps the 1000 DAI");
        console2.log("patched v9 close impact");
        console2.logInt(impact);
    }

    /// v10+ trades still pay half the skew on open and on close (100,000 USD on a 5,000,000 USD
    /// depth: raw 2e8, charged 1e8, fill 1,000 DAI each).
    function test_patched_v10TradesStillPayHalfSkew() public {
        (Dai dai, PriceImpact book) = _book();

        int256 closeImpact = book.getTradeSkewPriceImpactP(0, 0, true, TRADE, false, 10);
        assertEq(closeImpact, -1e8, "v10 long close: -1e8");
        assertEq(book.fillTaken(), 1_000e18, "close fill 1000 DAI");

        int256 openImpact = book.getTradeSkewPriceImpactP(0, 0, true, TRADE, true, 10);
        assertEq(openImpact, 1e8, "v10 long open: +1e8");
        assertEq(book.fillTaken(), 2_000e18, "open fill 1000 DAI");
        assertEq(dai.balanceOf(address(book)), 2_000e18, "book received both fills");
    }

    /// Increasing a pre-v10 trade pays the full skew (the open half was never charged).
    function test_patched_legacyIncreasePaysFullSkew() public {
        (Dai dai, PriceImpact book) = _book();

        int256 impact = book.getTradeSkewPriceImpactP(0, 0, true, TRADE, true, 9);
        assertEq(impact, 2e8, "v9 increase: full raw skew 2e8");
        assertEq(book.fillTaken(), 2_000e18, "fill 2000 DAI");
        assertEq(dai.balanceOf(address(this)), 8_000e18, "trader paid 2000 DAI");
    }

    /// A book built like the exploit's (useVersion = false), funded with 10,000 DAI for this test.
    function _book() internal returns (Dai dai, PriceImpact book) {
        dai = new Dai();
        book = new PriceImpact(dai, false);
        dai.mint(address(this), 10_000e18);
        dai.approve(address(book), type(uint256).max);
    }
}
