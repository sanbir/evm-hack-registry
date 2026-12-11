// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Trading.closeTradeMarket
// passes the notional to getLinkFee in collateral precision, (collateralAmount * leverage) / 1e3,
// as Pashov's H-05 recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/37794-h-05-closetrademarket-providing-wrong-value-when-triggering.sol";

// Patch verification for finding 37794 (Gains Network gTrade, Pashov H-05).
// The control (the bug reproduces on the original code) is the PoC's own test,
// test/37794-h-05-closetrademarket-providing-wrong-value-when-triggering_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37794PatchTest is Test {
    address constant ORACLE = address(0x3333333333333333333333333333333333333333);

    /// Same attack, patched Trading: the close quotes the correct 1e11 wei LINK fee, so
    /// settlement succeeds and the PoC's own `require(paid == 0, "paid")` (its assertion
    /// that the fee was zero) reverts. No USDC is left in the trading contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Trading trading = e.trading();
        Token usdc = e.usdc();
        assertEq(trading.fairFee(), 1e11, "setup: fair fee");

        vm.expectRevert(bytes("paid"));
        e.run();

        // The bug's harm (1000 USDC locked behind an unpaid oracle request) did not happen.
        assertEq(usdc.balanceOf(address(trading)), 0, "no USDC locked in trading");
        assertEq(usdc.balanceOf(address(e)), 1000e6, "trader keeps the 1000 USDC");
        assertFalse(trading.pending(), "no close stuck pending");
    }

    /// The same flow, step by step, without the PoC's bug assertions: the patched close
    /// pays the oracle the correct fee and settlement returns the full margin.
    function test_patched_closePaysOracleAndReturnsUsdc() public {
        Token usdc = new Token("USDC", 6);
        Token link = new Token("LINK", 18);
        Trading trading = new Trading(usdc, link, ORACLE);
        link.mint(address(trading), 1e11);
        usdc.mint(address(this), 1000e6);
        usdc.approve(address(trading), 1000e6);

        trading.openTrade();
        assertEq(usdc.balanceOf(address(trading)), 1000e6, "margin in");

        trading.closeTradeMarket();
        assertEq(trading.linkPaid(), 1e11, "fee = getLinkFee of the 10000 USDC notional");
        assertEq(trading.linkPaid(), trading.fairFee(), "fee matches fairFee");
        assertEq(link.balanceOf(ORACLE), 1e11, "oracle paid");
        assertTrue(trading.pending(), "close pending");

        trading.settle();
        assertFalse(trading.pending(), "settled");
        assertFalse(trading.open(), "position closed");
        assertEq(usdc.balanceOf(address(this)), 1000e6, "margin returned");
        assertEq(usdc.balanceOf(address(trading)), 0, "nothing locked");
    }
}
