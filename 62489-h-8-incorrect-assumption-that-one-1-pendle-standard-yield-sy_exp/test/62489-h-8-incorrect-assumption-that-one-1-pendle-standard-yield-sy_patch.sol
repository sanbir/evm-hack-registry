// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PendlePTOracle._getPTRate()
// always uses getPtToAssetRate (asset per PT), the unit the Yield Token's USD feed
// prices, instead of getPtToSyRate (SY per PT). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy.sol";

// Patch verification for finding 62489 (PendlePTOracle assumes 1 SY == 1 Yield Token).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62489-h-8-incorrect-assumption-that-one-1-pendle-standard-yield-sy_exp.sol.
//
// Run: forge test --offline -vv
contract PendleSyOraclePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched oracle: the PT is priced at its true 1.00, so the borrower
    /// can only draw what the collateral is worth and no bad debt is left behind.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        CollateralMarket market = e.market();
        MiniToken asset = e.asset();

        assertEq(e.ptOracle().useSyOracleRate(), true, "same configuration: useSyOracleRate = true");
        assertEq(e.buggyLimit(), 1000 ether, "borrow limit = true PT value, no 25% inflation");
        assertEq(e.trueValue(), 1000 ether, "true PT value");
        assertEq(market.debt(address(e)), 1000 ether, "debt fully backed by collateral");
        assertEq(asset.balanceOf(address(market)), 1000 ether, "suppliers keep 2000 - 1000 borrowed");
        assertEq(e.badDebt().balanceOf(SINK), 0, "no bad debt");

        emit log_named_decimal_uint("borrowable (patched oracle)", e.buggyLimit(), 18);
        emit log_named_decimal_uint("true collateral value      ", e.trueValue(), 18);
        emit log_named_decimal_uint("bad debt to suppliers      ", e.badDebt().balanceOf(SINK), 18);
    }

    /// The oracle still works for honest users: it answers the asset-rate price in either
    /// configuration, tracks the asset's USD price, and the market still lends against PT
    /// up to (and not beyond) its true value.
    function test_patched_oraclePricesPtAndMarketLends() public {
        Oracles oracles = new Oracles(1.25e18, 0.97e18, 2e8); // PT = 0.97 asset, asset = $2
        PendlePTOracle syConfigured = new PendlePTOracle(oracles, oracles, address(0xBEEF), 900, true);
        PendlePTOracle assetConfigured = new PendlePTOracle(oracles, oracles, address(0xBEEF), 900, false);
        assertEq(syConfigured.latestAnswer(), 1.94e18, "0.97 asset/PT x $2 = $1.94");
        assertEq(assetConfigured.latestAnswer(), 1.94e18, "same answer with useSyOracleRate = false");

        MiniToken pt = new MiniToken("PT");
        MiniToken asset = new MiniToken("asset");
        CollateralMarket market = new CollateralMarket(pt, asset, syConfigured);
        asset.mint(address(market), 10_000 ether);
        pt.mint(address(this), 100 ether);
        pt.transfer(address(market), 100 ether);
        market.deposit(100 ether);

        assertEq(market.ptValue(100 ether), 194 ether, "100 PT valued at 194");
        market.borrow(194 ether);
        assertEq(asset.balanceOf(address(this)), 194 ether, "borrowed up to the true value");

        vm.expectRevert(bytes("undercollateralized"));
        market.borrow(1);
    }
}
