// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): getRate() multiplies
// the precompile price by 10 ** szDecimals[spotMarket], the scaling Blueberry
// shipped in commit 289307e. The PoC oracle keeps getRate(uint32); szDecimals is
// stored per market at construction, as addAsset stores AssetDetails.szDecimals.
// Exploit.run() is unchanged.
import "../patch/src/test/61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue.sol";

// Patch verification for finding 61478 (getRate ignores szDecimals).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61478PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint32 internal constant HFUN_MARKET = 1;
    uint64 internal constant HFUN_RAW_PRICE = 37073000;
    uint8 internal constant HFUN_SZ_DECIMALS = 2;
    uint256 internal constant POSITION_QTY = 1000e18;

    /// Same run, patched oracle: getRate returns the true $37.073, so the
    /// exploit's 100x under-price checks fail and no misvaluation is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("rate not underpriced by szDecimals factor"));
        e.run();

        assertEq(MarkerUSD(address(e.usd())).balanceOf(SINK), 0, "no misvaluation recorded");
        assertEq(e.vuln().getRate(HFUN_MARKET), 37.073e18, "HFUN rate is the true $37.073");
        assertEq(e.consumer().valueOf(HFUN_MARKET, POSITION_QTY), 37073e18, "1000 HFUN valued at $37,073");
        assertEq(e.vuln().szDecimals(HFUN_MARKET), HFUN_SZ_DECIMALS, "HFUN szDecimals registered");
    }

    /// Honest pricing still works: HFUN (szDecimals=2) is scaled to 18 decimals,
    /// a szDecimals=0 market keeps the original 8-decimal scaling, and valueOf
    /// turns the rate into a USD position value.
    function test_patched_getRateAndValueOfStillWork() public {
        SpotPxPrecompile precompile = new SpotPxPrecompile();
        precompile.set(HFUN_MARKET, HFUN_RAW_PRICE);
        precompile.set(2, 10845000); // finding: szDecimals=0, 0.108 -> 10845000

        BlueberrySpotOracle hfun = new BlueberrySpotOracle(address(precompile), HFUN_MARKET, HFUN_SZ_DECIMALS);
        BlueberrySpotOracle eightDec = new BlueberrySpotOracle(address(precompile), 2, 0);
        OracleConsumer consumer = new OracleConsumer(IBaseOracle(address(hfun)));

        uint256 hfunRate = hfun.getRate(HFUN_MARKET);
        assertEq(hfunRate, 37.073e18, "HFUN scaled with szDecimals=2");
        assertEq(consumer.valueOf(HFUN_MARKET, POSITION_QTY), 37073e18, "position valued at the true USD");
        assertEq(consumer.valueOf(HFUN_MARKET, 1e18), 37.073e18, "1 HFUN");

        uint256 zeroSzRate = eightDec.getRate(2);
        assertEq(zeroSzRate, uint256(10845000) * 1e10, "szDecimals=0 keeps 8-decimal scaling");
        assertEq(zeroSzRate, 0.10845e18, "0.10845 USD");
    }
}
