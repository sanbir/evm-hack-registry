// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PerpEngine.settle scales
// ammBaseX18 and ammQuoteX18 by amountLp / supply before adding them to the position
// PnL, as Vertex's PerpEngine.calculatePositionPnl does. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/48378-improper-settlement-calculation-ottersec-none-vertex-protoco.sol";

// Patch verification for finding 48378 (Vertex PerpEngine settlement credits the whole AMM).
// The control (the overpayment happens on the original code) is the PoC's own test,
// test/48378-improper-settlement-calculation-ottersec-none-vertex-protoco_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48378PatchTest is Test {
    /// Same run, patched engine: settle pays the 20 quote LP share, so the exploit's
    /// check that it was paid the whole-pool 200 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 quote = e.quoteToken();
        PerpEngine engine = e.engine();

        vm.expectRevert(bytes("paid"));
        e.run();

        // Rolled back: the engine keeps its 200 quote, the trader received nothing.
        assertEq(quote.balanceOf(address(engine)), 200e18, "engine keeps 200");
        assertEq(quote.balanceOf(address(e)), 0, "trader got nothing");
        assertEq(e.paid(), 0, "no payout recorded");

        // The same settlement, run on its own: the 10-of-100 LP is paid 20, not 200.
        engine.depositLp(address(this), 10e18);
        int256 pnl = engine.settle(address(this), 1e18);
        assertEq(pnl, 20e18, "LP share 10 base + 10 quote at price 1");
        assertEq(pnl, engine.fairPnl(address(this), 1e18), "equals fairPnl");
        assertEq(quote.balanceOf(address(this)), 20e18, "received 20");
        assertEq(quote.balanceOf(address(engine)), 180e18, "180 stays for the other LPs");
        emit log_named_int("patched settle pnl", pnl);
    }

    /// Every LP is paid its own share: 10 and 90 of 100 LP settle for 20 and 180, which
    /// together are exactly the 200 the pool holds. Price is applied to the base share.
    function test_patched_settlementPaysEachLpShare() public {
        MockERC20 quote = new MockERC20();
        PerpEngine engine = new PerpEngine(quote);
        quote.mint(address(engine), 200e18);
        address a = address(0xA11CE);
        address b = address(0xB0B);

        engine.depositLp(a, 10e18);
        engine.depositLp(b, 90e18);
        assertEq(engine.settle(a, 1e18), 20e18, "10% share");
        assertEq(engine.settle(b, 1e18), 180e18, "90% share");
        assertEq(quote.balanceOf(a), 20e18, "a paid");
        assertEq(quote.balanceOf(b), 180e18, "b paid");
        assertEq(quote.balanceOf(address(engine)), 0, "pool paid out exactly once");

        // At price 2 the base share is worth twice as much: 2 * 10 + 10 = 30.
        PerpEngine engine2 = new PerpEngine(quote);
        quote.mint(address(engine2), 30e18);
        engine2.depositLp(a, 10e18);
        assertEq(engine2.settle(a, 2e18), 30e18, "price applies to the base share");

        // No LP balance and no position: nothing to settle.
        vm.expectRevert(bytes("pnl"));
        engine2.settle(address(0xC0FFEE), 1e18);
    }
}
