// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PythOracle.request
// stores current() and keeps the original != duplicate check, the body Perennial
// shipped in equilibria-xyz/perennial-v2#57 (commit dbf04a0). Everything else is
// the vulnerable file, including PythOracleFixed and the Exploit run().
import "../patch/src/test/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp.sol";

// Patch verification for finding 24299 (oracle request timestamp vs pending position).
// The control (the close is ignored on the original code) is the PoC's own test,
// test/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding24299PatchTest is Test {
    /// Same run, patched oracle: the close settles, so run()'s require that it was
    /// ignored reverts and nothing is left locked. Replaying the same open, commit,
    /// close and settle returns the 1,000 collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("close was applied"));
        e.run();

        assertEq(address(e.token()), address(0), "token deploy rolled back");
        assertEq(address(e.oracle()), address(0), "oracle deploy rolled back");
        assertEq(address(e.market()), address(0), "market deploy rolled back");
        assertEq(address(e.trader()), address(0), "trader deploy rolled back");

        CollateralToken token = new CollateralToken();
        PythOracle oracle = new PythOracle();
        Market market = new Market(token, oracle);
        Trader trader = new Trader(token, market);

        assertEq(block.timestamp, 1, "block timestamp");
        assertEq(oracle.current(), 100, "current rounds 1 up to 100");

        token.mint(address(trader), market.COLLATERAL());
        trader.open();
        assertEq(oracle.versionList(0), 100, "request key is current()");
        assertEq(market.pendingTimestamp(address(trader)), 100, "position stamped current()");
        assertEq(market.positionLong(address(trader)), market.POSITION_SIZE(), "long opened");
        assertEq(token.balanceOf(address(market)), 1_000 ether, "1000 posted");

        oracle.commitRequested(100e6);
        trader.close();
        market.settleClose(address(trader));

        assertFalse(market.closeIgnored(), "close applied");
        assertEq(market.positionLong(address(trader)), 0, "long closed");
        assertEq(token.balanceOf(address(market)), 0, "market holds nothing");
        assertEq(token.balanceOf(address(trader)), 1_000 ether, "trader received 1000");
        assertEq(oracle.versionList(0), oracle.current(), "keys match");

        console2.log("patched request key");
        console2.log(oracle.versionList(0));
        console2.log("trader collateral");
        console2.log(token.balanceOf(address(trader)));
        console2.log("market collateral");
        console2.log(token.balanceOf(address(market)));
    }

    /// An honest open still posts collateral, and a close at a later boundary is
    /// filled at that boundary's current() and returns the collateral.
    function test_patched_closeReturnsCollateral() public {
        CollateralToken token = new CollateralToken();
        PythOracle oracle = new PythOracle();
        Market market = new Market(token, oracle);
        Trader trader = new Trader(token, market);

        token.mint(address(trader), market.COLLATERAL());
        trader.open();
        oracle.commitRequested(100e6);
        // Same block: the close does not push a second version.
        trader.close();
        vm.expectRevert();
        oracle.versionList(1);
        market.settleClose(address(trader));

        assertEq(market.positionLong(address(trader)), 0, "same-block close");
        assertEq(token.balanceOf(address(trader)), 1_000 ether, "first 1000 back");
        assertEq(token.balanceOf(address(market)), 0, "market empty");

        vm.warp(101);
        assertEq(oracle.current(), 200, "101 rounds up to 200");
        token.mint(address(trader), market.COLLATERAL());
        trader.open();
        assertEq(oracle.versionList(1), 200, "later request is current()");
        assertEq(market.pendingTimestamp(address(trader)), 200, "new position timestamp");
        assertTrue(oracle.versionList(1) != block.timestamp, "request is not the raw timestamp");

        oracle.commitRequested(110e6);
        (int256 price, bool ok) = oracle.at(200);
        assertTrue(ok, "price at 200");
        assertEq(price, 110e6, "committed 110");
        trader.close();
        market.settleClose(address(trader));

        assertFalse(market.closeIgnored(), "later close applied");
        assertEq(market.positionLong(address(trader)), 0, "second long closed");
        assertEq(token.balanceOf(address(market)), 0, "market released the second deposit");
        assertEq(token.balanceOf(address(trader)), 2_000 ether, "both deposits returned");

        console2.log("later request key");
        console2.log(oracle.versionList(1));
        console2.log("trader collateral after both closes");
        console2.log(token.balanceOf(address(trader)));
    }
}
