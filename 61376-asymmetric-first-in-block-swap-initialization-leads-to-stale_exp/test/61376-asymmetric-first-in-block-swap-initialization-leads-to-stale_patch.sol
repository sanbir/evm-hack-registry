// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// PATCHED copy of the PoC contracts: Hook._before snapshots the opening
// reserves and stamps the block before the first swap. Exploit and HookFixed
// are unchanged.
import "../patch/src/test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale.sol";

// Patch verification for finding 61376 (asymmetric first-in-block snapshot).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61376PatchTest is Test {
    /// Same attack, patched Hook: the opening snapshot is taken even though the
    /// first swap moves the tick down, so the back-run is capped and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token tokenA = e.tokenA();
        Token tokenB = e.tokenB();
        Pool pool = e.pool();
        Hook hook = e.hook();
        Trader trader = e.trader();

        uint256 exploitA = tokenA.balanceOf(address(e));
        uint256 traderA = tokenA.balanceOf(address(trader));
        uint256 poolA = pool.reserveA();
        uint256 poolB = pool.reserveB();
        assertEq(exploitA, 400 ether, "front-run capital");
        assertEq(traderA, 100 ether, "victim inventory");
        assertEq(poolA, 1000 ether, "pool A");
        assertEq(poolB, 1000 ether, "pool B");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(tokenA.balanceOf(address(e)), exploitA, "searcher A unchanged");
        assertEq(tokenB.balanceOf(address(e)), 0, "searcher B unchanged");
        assertEq(tokenA.balanceOf(address(trader)), traderA, "victim still holds 100 A");
        assertEq(tokenB.balanceOf(address(trader)), 0, "victim received no B");
        assertEq(pool.reserveA(), poolA, "pool A unchanged");
        assertEq(pool.reserveB(), poolB, "pool B unchanged");
        assertEq(e.gained(), 0, "no profit booked");
        assertFalse(hook.ticksReady(), "checkpoint rolled back with the reverted run");
    }

    /// Honest swaps still work: the first fill of a block matches the constant-product
    /// quote, the opening reserves stay snapshotted after a downward tick, and a later
    /// reverse swap in the same block is capped at that opening quote.
    function test_patched_swapsStillWorkAndCapAtOpen() public {
        Token tokenA = new Token("Token A", "TKA", 18);
        Token tokenB = new Token("Token B", "TKB", 18);
        Pool pool = new Pool(tokenA, tokenB);
        Hook hook = new Hook(tokenA, tokenB, pool);
        pool.setHook(address(hook));
        tokenA.mint(address(this), 1500 ether);
        tokenB.mint(address(this), 1000 ether);
        tokenA.approve(address(pool), 1000 ether);
        tokenB.approve(address(pool), 1000 ether);
        pool.seed(1000 ether, 1000 ether);
        tokenA.approve(address(hook), type(uint256).max);
        tokenB.approve(address(hook), type(uint256).max);

        uint256 firstOut = hook.swapAforB(100 ether);
        assertEq(firstOut, 90909090909090909090, "first swap fills at the open quote");
        assertTrue(hook.ticksReady(), "opening snapshot armed");
        assertEq(hook.snapA(), 1000 ether, "snap A is the open reserve");
        assertEq(hook.snapB(), 1000 ether, "snap B is the open reserve");
        assertEq(hook.blockNumber(), block.number, "block stamped in _before");

        uint256 backOut = hook.swapBforA(firstOut);
        assertEq(backOut, 83333333333333333332, "reverse swap capped at the open quote");
        assertLt(backOut, 100 ether, "round trip does not profit");
        assertEq(tokenA.balanceOf(address(this)), 1500 ether - 1000 ether - 100 ether + backOut);
    }
}
