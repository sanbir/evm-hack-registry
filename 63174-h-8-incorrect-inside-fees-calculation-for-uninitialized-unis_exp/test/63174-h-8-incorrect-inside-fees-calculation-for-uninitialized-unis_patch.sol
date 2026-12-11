// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PoolLib.getInsideFees reads an
// uninitialized Uniswap tick as Uniswap would initialize it (feeGrowthOutside = feeGrowthGlobal
// when the tick is at or below the current tick, else 0), the fix Ammplify shipped for Sherlock
// issue 422. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis.sol";

// Patch verification for finding 63174 (inflated inside fees on uninitialized ticks).
// The control (the position gets stuck on the original code) is the PoC's own test,
// test/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmmplifyInsideFeesPatchTest is Test {
    int24 internal constant LOW = 720;
    int24 internal constant HIGH = 960;

    /// Same attack, patched getInsideFees: the snapshot taken on uninitialized ticks is 0,
    /// not feeGrowthGlobal, so the run's check that it got the inflated value reverts. Then the
    /// exploit's own steps, replayed one by one, leave the position adjustable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUniPool pool = e.pool();
        LiqWalker walker = e.walker();

        vm.expectRevert(bytes("inflated to feeGrowthGlobal"));
        e.run();

        assertEq(walker.nodeFeeGrowthInside0X128(), 0, "no snapshot stored");
        assertFalse(walker.stuck(), "not stuck");
        assertFalse(e.positionStuck(), "exploit saw no stuck position");

        // The same sequence the exploit runs, step by step, on the patched walker.
        pool.setGlobal(1e30, 1e30);
        pool.setCurrent(840);
        walker.openPosition(LOW, HIGH);
        assertEq(walker.nodeFeeGrowthInside0X128(), 0, "snapshot 0 on uninitialized ticks, not 1e30");
        assertEq(walker.nodeFeeGrowthInside1X128(), 0, "snapshot 0 (token1)");

        pool.setTick(LOW, true, 5e29, 5e29);
        pool.setTick(HIGH, true, 5e29, 5e29);
        walker.compound(LOW, HIGH); // reverted with "underflow feeDiffInside" on the original code
        assertFalse(walker.stuck(), "position can still be adjusted");
        console2.log("patched snapshot on uninitialized ticks", walker.nodeFeeGrowthInside0X128());
    }

    /// The position opened on an empty range earns fees normally afterwards: Uniswap initializes
    /// the ticks on mint (lower outside = global, upper outside = 0), fees accrue, compound works.
    function test_patched_emptyRangeAccruesFees() public {
        MockUniPool pool = new MockUniPool();
        LiqWalker walker = new LiqWalker(pool);
        pool.setGlobal(1e30, 2e30);
        pool.setCurrent(840);

        walker.openPosition(LOW, HIGH);
        assertEq(walker.nodeFeeGrowthInside0X128(), 0, "inside 0 before mint");
        assertEq(walker.nodeFeeGrowthInside1X128(), 0, "inside 0 before mint (token1)");

        // Mint: Uniswap's Tick.update sets outside = global for tick <= current, 0 above it.
        pool.setTick(LOW, true, 1e30, 2e30);
        pool.setTick(HIGH, true, 0, 0);
        walker.compound(LOW, HIGH);

        // Swaps inside the range grow the global accumulators.
        pool.setGlobal(1e30 + 7e18, 2e30 + 3e18);
        walker.compound(LOW, HIGH); // feeDiff = 7e18 - 0, no underflow
        assertFalse(walker.stuck(), "not stuck");
        walker.openPosition(LOW, HIGH); // a new snapshot reads the inside growth
        assertEq(walker.nodeFeeGrowthInside0X128(), 7e18, "inside growth = fees earned in range");
        assertEq(walker.nodeFeeGrowthInside1X128(), 3e18, "inside growth (token1)");
    }

    /// Initialized ticks give the standard Uniswap values in all three branches, and an
    /// uninitialized range gives 0 wherever the price is.
    function test_patched_insideFeesMatchUniswap() public {
        MockUniPool pool = new MockUniPool();
        LiqWalker walker = new LiqWalker(pool);
        pool.setGlobal(100e18, 100e18);

        // Uninitialized range: 0 below, inside and above it.
        int24[3] memory prices = [int24(600), int24(840), int24(1000)];
        for (uint256 i; i < 3; ++i) {
            pool.setCurrent(prices[i]);
            walker.openPosition(LOW, HIGH);
            assertEq(walker.nodeFeeGrowthInside0X128(), 0, "uninitialized range has no inside growth");
        }

        // Initialized ticks: lower outside 30, upper outside 10.
        pool.setTick(LOW, true, 30e18, 30e18);
        pool.setTick(HIGH, true, 10e18, 10e18);
        pool.setCurrent(840); // inside: global - lower - upper
        walker.openPosition(LOW, HIGH);
        assertEq(walker.nodeFeeGrowthInside0X128(), 60e18, "inside branch");
        pool.setCurrent(600); // below: lower - upper
        walker.openPosition(LOW, HIGH);
        assertEq(walker.nodeFeeGrowthInside0X128(), 20e18, "below branch");
        pool.setTick(HIGH, true, 50e18, 50e18);
        pool.setCurrent(1000); // above: upper - lower
        walker.openPosition(LOW, HIGH);
        assertEq(walker.nodeFeeGrowthInside0X128(), 20e18, "above branch");
    }
}
