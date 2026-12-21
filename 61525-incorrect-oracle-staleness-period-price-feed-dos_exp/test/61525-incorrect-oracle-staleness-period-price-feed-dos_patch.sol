// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PriceOracle.getPrice
// checks freshness against the feed's own heartbeat, the per-asset staleness
// CAP Labs shipped in PR #93. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/61525-incorrect-oracle-staleness-period-price-feed-dos.sol";

// Patch verification for finding 61525 (global staleness rejects a valid slow feed).
// The control (the false rejection happens on the original code) is the PoC's own test,
// test/61525-incorrect-oracle-staleness-period-price-feed-dos_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61525PatchTest is Test {
    address internal constant SLOW_ASSET = address(0xBEEF);
    address internal constant FAST_ASSET = address(0xCAFE);

    /// Same run, patched oracle: a 5000-second-old daily feed is accepted, so the
    /// exploit's check that getPrice reverted fails and the price stays readable.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        PriceOracle oracle = exploit.oracle();

        vm.expectRevert(bytes("oracle did not demonstrate false staleness"));
        exploit.run();

        // run() rolled back: the DoS flags were never stored.
        assertFalse(exploit.staleFeedDos(), "false staleness not recorded");
        assertFalse(exploit.heartbeatWouldAccept(), "heartbeat flag rolled back");

        // Replay the same configuration the exploit builds, then read the price.
        oracle.initialize(3_600);
        oracle.setFeed(SLOW_ASSET, 1_000e8, 95_000, 86_400);
        uint256 price = oracle.getPrice(SLOW_ASSET, 100_000);
        assertEq(price, 1_000e8, "daily feed still priced at age 5000");
        assertEq(oracle.staleness(), 3_600, "global period still stored");
    }

    /// Honest reads still work: a daily feed inside its heartbeat is served, a
    /// daily feed past 86400 is rejected, and an hourly feed still uses 3600.
    function test_patched_mixedHeartbeatsStillPriceAndRejectStale() public {
        PriceOracle oracle = new PriceOracle();
        oracle.initialize(3_600);

        oracle.setFeed(SLOW_ASSET, 1_000e8, 95_000, 86_400);
        assertEq(oracle.getPrice(SLOW_ASSET, 100_000), 1_000e8, "daily age 5000");
        assertEq(oracle.getPrice(SLOW_ASSET, 95_000 + 86_400), 1_000e8, "daily at heartbeat");

        vm.expectRevert(bytes("stale price"));
        oracle.getPrice(SLOW_ASSET, 95_000 + 86_400 + 1);

        oracle.setFeed(FAST_ASSET, 2_000e8, 95_000, 3_600);
        assertEq(oracle.getPrice(FAST_ASSET, 95_000 + 3_600), 2_000e8, "hourly at heartbeat");

        vm.expectRevert(bytes("stale price"));
        oracle.getPrice(FAST_ASSET, 100_000);
    }
}
