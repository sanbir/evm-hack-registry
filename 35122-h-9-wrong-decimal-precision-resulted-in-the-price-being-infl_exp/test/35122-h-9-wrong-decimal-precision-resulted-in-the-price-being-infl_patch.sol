// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PendlePTOracle always reads
// Pendle's 18-decimal PT rate and returns (ptRate * baseToUSD) / baseToUSDDecimals, the
// fix Notional shipped (leveraged-vaults PR #97 and follow-up commit 3c5e130). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl.sol";

// Patch verification for finding 35122 (PendlePTOracle divides an 18-decimal rate by 10**6).
// The control (the over-borrow happens on the original code) is the PoC's own test,
// test/35122-h-9-wrong-decimal-precision-resulted-in-the-price-being-infl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35122PatchTest is Test {
    /// Same attack, patched oracle: the price is the fair 978105526311722494, the vault
    /// would lend only 978105 USDC units, so the exploit's check for the inflated price
    /// fails and the whole run (deposit and borrow) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken usdc = e.usdc();
        MiniToken pt = e.pt();
        LeveragedVault vault = e.vault();

        vm.expectRevert(bytes("inflated price"));
        e.run();

        // Nothing left the vault; the attacker keeps only its PT.
        assertEq(usdc.balanceOf(address(vault)), e.SEED(), "vault keeps all its USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker borrowed nothing");
        assertEq(pt.balanceOf(address(e)), e.ONE_PT(), "deposit rolled back");
        assertEq(vault.collateral(address(e)), 0, "no collateral booked");

        // With the same feeds the patched oracle returns the fair price, and one PT
        // is worth the fair 978105 USDC units of borrowing, not 978105526311722494.
        int256 price = e.oracle().latestAnswer();
        assertEq(price, e.FAIR_PRICE(), "fair price");
        assertEq(vault.quoteBorrow(price, e.ONE_PT()), e.FAIR_BORROW(), "fair borrow of 1 PT");
        console2.log("patched price");
        console2.logInt(price);
    }

    /// An honest borrower still gets exactly the fair value of the PT: deposit 1 PT-fUSDC
    /// (6 decimals) and borrow the full limit.
    function test_patched_honestBorrowGetsFairValue() public {
        (PendlePTOracle oracle, MiniToken pt, MiniToken usdc, LeveragedVault vault) = _deploy(6);
        assertEq(oracle.ptDecimals(), int256(10**6), "PT still has 6 decimals");

        pt.mint(address(this), 1e6);
        pt.approve(address(vault), 1e6);
        vault.deposit(1e6);
        assertEq(vault.borrowLimit(address(this)), 978105, "limit = 0.978105 USDC");
        vault.borrowMax();
        assertEq(usdc.balanceOf(address(this)), 978105, "borrowed the fair value");
        assertEq(usdc.balanceOf(address(vault)), 1e24 - 978105, "vault paid only that");
    }

    /// The price no longer depends on the PT token's decimals: an 18-decimal PT with the
    /// same feeds gets the same 18-decimal USD price and the same borrow for one whole PT.
    function test_patched_priceIndependentOfPtDecimals() public {
        (PendlePTOracle oracle6,,, LeveragedVault vault6) = _deploy(6);
        (PendlePTOracle oracle18,,, LeveragedVault vault18) = _deploy(18);
        assertEq(oracle18.ptDecimals(), int256(10**18), "18-decimal PT");

        int256 p6 = oracle6.latestAnswer();
        int256 p18 = oracle18.latestAnswer();
        // 978197897539187120 * 99990557 / 1e8
        assertEq(p6, 978105526311722494, "6-decimal PT price");
        assertEq(p18, p6, "same price for an 18-decimal PT");
        assertEq(vault6.quoteBorrow(p6, 1e6), vault18.quoteBorrow(p18, 1e18), "same borrow per whole PT");
    }

    function _deploy(uint8 ptDecimals_)
        internal
        returns (PendlePTOracle oracle, MiniToken pt, MiniToken usdc, LeveragedVault vault)
    {
        BaseUsdFeed feeds = new BaseUsdFeed();
        pt = new MiniToken("PT", "PT", ptDecimals_);
        usdc = new MiniToken("USD Coin", "USDC", 6);
        PendleMarket market = new PendleMarket(address(pt));
        PendleRateOracle pendle = new PendleRateOracle();
        oracle = new PendlePTOracle(IPendleMarket(address(market)), feeds, pendle, false);
        vault = new LeveragedVault(oracle, pt, usdc);
        usdc.mint(address(vault), 1e24);
    }
}
