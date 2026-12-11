// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidityFacet's
// _removeLiquidityFromPool subtracts the full outAmount (netOut + pFee) from
// poolAmount, as the audit recommends. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import {
    Asset,
    Exploit,
    LiquidityFacet,
    Lp
} from "../patch/src/test/57740-h-03-inaccurate-accounting-in-removeliquidity-overstating-li.sol";

// Patch verification for finding 57740 (Hyperhyper H-03, poolAmount drops by the net only).
// The control (the bug shows on the original code) is the PoC's own test,
// test/57740-h-03-inaccurate-accounting-in-removeliquidity-overstating-li_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57740PatchTest is Test {
    address constant FEE_TO = address(0xFEEE);

    /// Same run, patched pool: after the first removal poolAmount equals the 500 tokens left,
    /// so the Exploit's check that it is 550 reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidityFacet pool = e.pool();
        Asset token = e.token();
        assertFalse(pool.chargeFull(), "setup: deployed with the vulnerable flag");

        vm.expectRevert(bytes("poolAmount is 550"));
        e.run();

        // Nothing moved: the pool keeps its 1000 tokens and its books match them.
        assertEq(pool.poolAmount(), 1000 ether, "poolAmount unchanged");
        assertEq(token.balanceOf(address(pool)), 1000 ether, "pool still holds 1000");
        assertEq(token.balanceOf(FEE_TO), 0, "no fee paid");
        assertEq(pool.shortfall(address(e.lp2())), 0, "no shortfall");

        // The first removal on its own: books follow the tokens, the later LP is not short.
        e.lp1().pull(pool, 500 ether);
        assertEq(pool.poolAmount(), 500 ether, "poolAmount 500 after the removal");
        assertEq(token.balanceOf(address(pool)), 500 ether, "500 tokens left");
        assertEq(pool.shortfall(address(e.lp2())), 0, "later LP is not short");
        assertEq(pool.owed(address(e.lp2())), 500 ether, "later LP is owed 500");
    }

    /// Honest LPs can both exit in full on the patched pool, even when it is deployed with
    /// chargeFull = false (the flag no longer changes the accounting).
    function test_patched_bothLpsWithdrawInFull() public {
        Asset token = new Asset();
        Lp lp1 = new Lp();
        Lp lp2 = new Lp();
        LiquidityFacet pool = new LiquidityFacet(token, FEE_TO, false);
        pool.seed(address(lp1), address(lp2), 500 ether);

        (uint256 net1, uint256 fee1) = lp1.pull(pool, 500 ether);
        assertEq(net1, 450 ether, "first LP net");
        assertEq(fee1, 50 ether, "first LP fee");
        assertEq(pool.poolAmount(), token.balanceOf(address(pool)), "books match tokens");

        (uint256 net2, uint256 fee2) = lp2.pull(pool, 500 ether);
        assertEq(net2, 450 ether, "later LP net");
        assertEq(fee2, 50 ether, "later LP fee");
        assertEq(token.balanceOf(address(lp1)), 450 ether, "first LP paid");
        assertEq(token.balanceOf(address(lp2)), 450 ether, "later LP paid");
        assertEq(token.balanceOf(FEE_TO), 100 ether, "fee receiver holds both fees");
        assertEq(pool.protocolFee(), 100 ether, "protocolFee tracks both fees");
        assertEq(pool.poolAmount(), 0, "accounting is zero");
        assertEq(token.balanceOf(address(pool)), 0, "pool is empty");
        assertEq(pool.totalLp(), 0, "no LP left");
    }
}
