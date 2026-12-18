// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StableOracleDAI.getPriceUSD()
// flips the Chainlink DAI/ETH print (ETH per DAI) into DAI per WETH with 1e36 / price before
// averaging it with the pool quote, the fix USSD shipped in USSDofficial/ussd-contracts commit
// 58d1fe0. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas.sol";

/// Feeds with settable values, to check the patched formula away from the PoC's constants.
contract SettableFeeds {
    uint256 public ethUsd;
    uint256 public poolDaiPerWeth;
    int256 public chainlinkEthPerDai;

    function set(uint256 _ethUsd, uint256 _poolDaiPerWeth, int256 _chainlinkEthPerDai) external {
        ethUsd = _ethUsd;
        poolDaiPerWeth = _poolDaiPerWeth;
        chainlinkEthPerDai = _chainlinkEthPerDai;
    }

    function getPriceUSD() external view returns (uint256) {
        return ethUsd;
    }

    function quoteSpecificPoolsWithTimePeriod(uint256, address, address, address[] calldata, uint32)
        external
        view
        returns (uint256)
    {
        return poolDaiPerWeth;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, chainlinkEthPerDai, 0, 0, 1);
    }
}

// Patch verification for finding 19130 (StableOracleDAI averages DAI per WETH with ETH per DAI).
// The control (the bug on the original code) is the PoC's own test,
// test/19130-h-1-stableoracledai-calculates-getpriceusd-with-inverted-bas_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19130PatchTest is Test {
    /// Same run, patched oracle: getPriceUSD is $1, so 1 DAI mints the fair 1,000,000 units and
    /// the PoC's own `require(price == BUGGY_PRICE, "inverted price")` reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StableOracleDAI oracle = e.oracle();
        MiniToken dai = e.dai();
        MiniToken ussd = e.ussd();
        USSDMinter minter = e.minter();

        uint256 price = oracle.getPriceUSD();
        emit log_named_uint("patched getPriceUSD", price);
        assertEq(price, 1e18, "DAI is priced at $1, not 799680127948820");

        vm.expectRevert(bytes("inverted price"));
        e.run();

        // The collapsed price never reached a mint: nothing was taken or under-minted.
        assertEq(dai.balanceOf(address(minter)), 0, "minter holds no DAI");
        assertEq(ussd.balanceOf(address(e)), 0, "no 799-unit mint");
        assertEq(e.minted(), 0, "minted not stored");

        // The same deposit against the patched oracle mints the fair amount.
        dai.mint(address(this), 1e18);
        dai.approve(address(minter), 1e18);
        uint256 minted = minter.mintForToken(1e18);
        emit log_named_uint("patched mint for 1 DAI", minted);
        assertEq(minted, 1_000_000, "1 DAI mints 1.000000 USSD");
        assertEq(ussd.balanceOf(address(this)), 1_000_000, "fair balance");
    }

    /// The patched formula prices DAI correctly away from $1 too, when both legs agree.
    function test_patched_priceTracksBothLegs() public {
        SettableFeeds feeds = new SettableFeeds();
        StableOracleDAI oracle = new StableOracleDAI(address(feeds));

        // DAI at $1.00: ETH/USD 2000, 2000 DAI per WETH, 0.0005 ETH per DAI.
        feeds.set(2000e18, 2000e18, 0.0005e18);
        assertEq(oracle.getPriceUSD(), 1e18, "DAI = $1.00");

        // DAI at $0.50: ETH/USD 2000, 4000 DAI per WETH, 0.00025 ETH per DAI.
        feeds.set(2000e18, 4000e18, 0.00025e18);
        assertEq(oracle.getPriceUSD(), 0.5e18, "DAI = $0.50");

        // DAI at $1.25: ETH/USD 2500, 2000 DAI per WETH, 0.0005 ETH per DAI.
        feeds.set(2500e18, 2000e18, 0.0005e18);
        assertEq(oracle.getPriceUSD(), 1.25e18, "DAI = $1.25");

        // The legs are now averaged in the same unit: pool 2000, Chainlink 1/0.000625 = 1600
        // DAI per WETH; average 1800, so DAI = 2000 / 1800.
        feeds.set(2000e18, 2000e18, 0.000625e18);
        assertEq(oracle.getPriceUSD(), uint256(2000e18 * 1e18) / 1800e18, "average of 2000 and 1600");

        // And it equals the PoC's reference fixed oracle on its constants.
        PriceFeeds pocFeeds = new PriceFeeds();
        assertEq(
            new StableOracleDAI(address(pocFeeds)).getPriceUSD(),
            new StableOracleDAIFixed(address(pocFeeds)).getPriceUSD(),
            "same as the reference fix"
        );
    }
}
