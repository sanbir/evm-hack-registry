// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StableOracleDAI.getPriceUSD
// averages the Chainlink DAI/ETH answer as is, without the `* 1e10` that treated the
// 18-decimal feed as 8 decimals. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco.sol";

/// Feeds with settable values, for the functionality test. Same three entry points as
/// the PoC's PriceFeeds; every value is 18 decimals, like Chainlink DAI/ETH.
contract SettableFeeds {
    uint256 public ethUsd;
    uint256 public dexQuote;
    int256 public feedAnswer;

    function set(uint256 _ethUsd, uint256 _dexQuote, int256 _feedAnswer) external {
        ethUsd = _ethUsd;
        dexQuote = _dexQuote;
        feedAnswer = _feedAnswer;
    }

    function getPriceUSD() external view returns (uint256) {
        return ethUsd;
    }

    function quoteSpecificPoolsWithTimePeriod(uint256, address, address, address[] calldata, uint32)
        external
        view
        returns (uint256)
    {
        return dexQuote;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, feedAnswer, 0, 0, 1);
    }
}

// Patch verification for finding 19133 (StableOracleDAI scales an 18-decimal feed by 1e10).
// The control (the over-mint happens on the original code) is the PoC's own test,
// test/19133-h-4-the-price-from-stableoracledai-is-returned-with-the-inco_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19133PatchTest is Test {
    /// Same run, patched oracle: DAI is priced at 1e18, so 1 DAI mints exactly 1 USSD.
    /// The exploit's check that it got the buggy 5000000025000000125000000625 USSD fails
    /// with "overmint" and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken dai = e.dai();
        MiniToken ussd = e.ussd();
        USSDMinter minter = e.minter();

        assertEq(e.oracle().getPriceUSD(), 1e18, "patched DAI/USD is 1e18");

        vm.expectRevert(bytes("overmint"));
        e.run();

        // Rolled back: no USSD issued, the attacker still holds its 1 DAI.
        assertEq(ussd.totalSupply(), 0, "no USSD minted");
        assertEq(ussd.balanceOf(address(e)), 0, "attacker got no USSD");
        assertEq(dai.balanceOf(address(e)), 1e18, "attacker keeps its 1 DAI");
        assertEq(dai.balanceOf(address(minter)), 0, "minter pulled nothing");

        // What the same deposit now mints: 1e18 USSD, not ~5e27.
        uint256 price = e.oracle().getPriceUSD();
        uint256 wouldMint = uint256(1e18) * 1e18 / price;
        assertEq(wouldMint, 1e18, "1 DAI -> 1 USSD");
        assertLt(wouldMint, e.BUGGY_MINT(), "far below the buggy mint");
        console2.log("patched DAI/USD price", price);
        console2.log("patched mint for 1 DAI", wouldMint);
    }

    /// An honest depositor goes through the patched minter and gets the fair amount, and
    /// the oracle tracks the feeds: 1e18 when both DAI legs agree with ETH/USD, still
    /// 1e18 when the two legs straddle it, and below 1e18 when DAI is cheap.
    function test_patched_honestMintAndPriceTracksFeeds() public {
        SettableFeeds feeds = new SettableFeeds();
        StableOracleDAI oracle = new StableOracleDAI(address(feeds));
        MiniToken dai = new MiniToken("Dai", "DAI", 18);
        MiniToken ussd = new MiniToken("USSD", "USSD", 18);
        USSDMinter minter = new USSDMinter(address(dai), address(ussd), address(oracle));

        // ETH = $2000; the DEX quote and the Chainlink answer are both 2000 (18 decimals).
        feeds.set(2000e18, 2000e18, 2000e18);
        assertEq(oracle.getPriceUSD(), 1e18, "DAI at par");

        address user = address(0xBEEF);
        dai.mint(user, 250e18);
        vm.startPrank(user);
        dai.approve(address(minter), 250e18);
        minter.mintForToken(250e18);
        vm.stopPrank();
        assertEq(ussd.balanceOf(user), 250e18, "250 DAI mints 250 USSD");
        assertEq(dai.balanceOf(address(minter)), 250e18, "minter holds the collateral");
        assertEq(ussd.totalSupply(), 250e18, "supply backed 1:1");

        // The two legs are averaged with equal weight.
        feeds.set(2000e18, 1990e18, 2010e18);
        assertEq(oracle.getPriceUSD(), 1e18, "average of 1990 and 2010 is 2000");

        // DAI worth $0.80: 2500 DAI per ETH on both legs.
        feeds.set(2000e18, 2500e18, 2500e18);
        assertEq(oracle.getPriceUSD(), 0.8e18, "DAI at $0.80");
    }
}
