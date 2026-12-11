// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MathHelper.ammEquilibrium
// returns quote.fromInt() instead of quote.toInt(), the change Vertex made after
// OtterSec's finding. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/48376-improper-unit-conversion-in-ammequilibrium-ottersec-none-ver.sol";

// Patch verification for finding 48376 (ammEquilibrium scales the quote down by 1e18).
// The control (the quote is 1 instead of 1e36 on the original code) is the PoC's own test,
// test/48376-improper-unit-conversion-in-ammequilibrium-ottersec-none-ver_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48376PatchTest is Test {
    /// Same run, patched pool: the equilibrium quote is 1e36, so the exploit's check that
    /// the quote came back as 1 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        QuoteToken token = e.token();
        EquilibriumPool pool = e.pool();
        address trader = address(e.trader());

        vm.expectRevert(bytes("quote toInt"));
        e.run();

        // Nothing was underpaid: the run's mint and swap were rolled back with it.
        assertEq(token.balanceOf(address(pool)), 0, "pool keeps nothing");
        assertEq(token.balanceOf(trader), 0, "no 1-unit payout");
        assertEq(pool.paid(), 0, "no swap recorded");

        // The same state the exploit builds (1e36 minted onto the pool), swapped on the
        // patched pool: the trader is paid the fair 1e36 and the pool keeps 0.
        token.mint(address(pool), 1e36);
        pool.swap();
        assertEq(pool.baseOut(), int256(1e36), "base leg");
        assertEq(pool.quoteOut(), int256(1e36), "quote leg scaled up like the base");
        assertEq(pool.paid(), 1e36, "paid the fair quote");
        assertEq(token.balanceOf(trader), 1e36, "trader paid in full");
        assertEq(token.balanceOf(address(pool)), 0, "pool keeps no shortfall");
        console2.log("patched paid quote");
        console2.log(pool.paid());
    }

    /// The patched ammEquilibrium returns both legs in X18 at the requested price for
    /// other reserves and prices, matches the PoC's fromInt reference, and still returns
    /// (0, 0) for an empty pool.
    function test_patched_equilibriumAtOtherPrices() public pure {
        // 4 base x 1 quote at price 0.25: equilibrium is 4 base and 1 quote.
        (int256 b1, int256 q1) = MathHelper.ammEquilibrium(4e36, 1e36, 0.25e18);
        assertEq(b1, 4e36, "base 4e36");
        assertEq(q1, 1e36, "quote 1e36");
        assertEq(q1 * 1e18 / b1, 0.25e18, "quote/base is the price");

        // 1 base x 4 quote at price 4: equilibrium is 1 base and 4 quote.
        (int256 b2, int256 q2) = MathHelper.ammEquilibrium(1e36, 4e36, 4e18);
        assertEq(b2, 1e36, "base 1e36");
        assertEq(q2, 4e36, "quote 4e36");
        assertEq(q2 * 1e18 / b2, 4e18, "quote/base is the price");

        // Same result as the fromInt reference the PoC's control uses.
        (int256 rb, int256 rq) = MathHelper.ammEquilibriumFixed(1e36, 4e36, 4e18);
        assertEq(b2, rb, "base matches reference");
        assertEq(q2, rq, "quote matches reference");

        (int256 b0, int256 q0) = MathHelper.ammEquilibrium(0, 0, 1e18);
        assertEq(b0, 0, "empty base");
        assertEq(q0, 0, "empty quote");
    }
}
