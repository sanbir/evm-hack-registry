// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RevenueHandler.melt() derives
// minimumAmountOut from the pool's start-of-block oracle rate minus a 1% tolerance instead
// of using the input amount (the 1:1 assumption), and the mock Pool gains that oracle
// (standing in for the EMA/TWAP oracle a real Curve/Uniswap pool exposes). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38184-slippage-protection-is-inaccurate-immunefi-alchemix-git.sol";

// Patch verification for finding 38184 (Alchemix RevenueHandler._melt slippage check).
// The control (the sandwich succeeds on the original code) is the PoC's own test,
// test/38184-slippage-protection-is-inaccurate-immunefi-alchemix-git_exp.sol.
//
// Run locally (no fork): forge test --offline -vv
contract SlippagePatchTest is Test {
    uint256 constant REVENUE = 1_000 ether;

    function _fresh() internal returns (MockWETH weth, MockAlETH aleth, Pool pool, RevenueHandler rh) {
        weth = new MockWETH();
        aleth = new MockAlETH();
        pool = new Pool(weth, aleth, 1_000_000 ether, 1_120_000 ether);
        weth.mint(address(pool), 1_000_000 ether);
        aleth.mint(address(pool), 1_120_000 ether);
        rh = new RevenueHandler(weth, pool);
        weth.mint(address(rh), REVENUE);
    }

    /// Same Exploit, same calls, patched contracts: the front-run moves the spot price but
    /// not the oracle, so melt()'s minimumAmountOut (~1108.8 alETH) is above the ~1015 alETH
    /// the manipulated pool would pay. The melt reverts with "slippage" and the whole
    /// sandwich unwinds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockWETH weth = e.weth();
        MockAlETH aleth = e.aleth();
        Pool pool = e.pool();
        RevenueHandler rh = e.revenueHandler();

        uint256 fairDy = pool.getDyWethToAleth(REVENUE);
        uint256 minOut = (REVENUE * pool.priceOracle() / 1e18) * rh.SLIPPAGE_BPS() / rh.BPS();
        emit log_named_decimal_uint("fair melt output (alETH)", fairDy, 18);
        emit log_named_decimal_uint("patched minimumAmountOut", minOut, 18);

        vm.expectRevert(bytes("slippage"));
        e.run();

        // No value moved: the revenue is still in RevenueHandler, the attacker kept exactly
        // its 50,000 WETH, and the pool is untouched.
        assertEq(weth.balanceOf(address(rh)), REVENUE, "revenue not melted at a bad rate");
        assertEq(aleth.balanceOf(address(rh)), 0, "no alETH received at the manipulated rate");
        assertEq(weth.balanceOf(address(e)), e.ATTACKER_FRONTRUN_WETH(), "attacker gained nothing");
        assertEq(pool.reserveWeth(), e.INITIAL_WETH_RESERVE(), "pool WETH reserve unchanged");
        assertEq(pool.reserveAleth(), e.INITIAL_ALETH_RESERVE(), "pool alETH reserve unchanged");
    }

    /// The same front-run done by hand inside one block, then melt(): reverts, and the
    /// revenue stays in RevenueHandler (the vulnerable code accepted ~1015 alETH here).
    function test_patched_frontrunMeltReverts() public {
        (MockWETH weth,, Pool pool, RevenueHandler rh) = _fresh();
        weth.mint(address(this), 50_000 ether);
        pool.swapWethToAleth(50_000 ether, 0);
        emit log_named_decimal_uint("manipulated melt output (alETH)", pool.getDyWethToAleth(REVENUE), 18);

        vm.expectRevert(bytes("slippage"));
        rh.melt();
        assertEq(weth.balanceOf(address(rh)), REVENUE, "revenue kept for a later, fair melt");
    }

    /// Honest flow: with no manipulation the melt goes through and receives the pool's fair
    /// rate (~1118.88 alETH for 1000 WETH), exactly as the original code did.
    function test_patched_meltAtFairRateStillWorks() public {
        (MockWETH weth, MockAlETH aleth, Pool pool, RevenueHandler rh) = _fresh();
        uint256 fairDy = pool.getDyWethToAleth(REVENUE);
        uint256 got = rh.melt();
        emit log_named_decimal_uint("melt output (alETH)", got, 18);
        assertEq(got, fairDy, "melt receives the fair rate");
        assertEq(aleth.balanceOf(address(rh)), fairDy, "alETH delivered");
        assertEq(weth.balanceOf(address(rh)), 0, "all revenue melted");
    }

    /// Ordinary trading still lets the melt through: a 2,000 WETH user swap earlier in the
    /// same block moves the rate ~0.4%, inside the 1% tolerance. And after a large trade in
    /// an earlier block the oracle follows the new price, so the melt is not stuck either.
    function test_patched_meltToleratesNormalFlowAndNewBlocks() public {
        (MockWETH weth,, Pool pool, RevenueHandler rh) = _fresh();
        weth.mint(address(this), 2_000 ether);
        pool.swapWethToAleth(2_000 ether, 0);
        uint256 got = rh.melt();
        assertGt(got, REVENUE, "melt clears after ordinary same-block flow");

        // New revenue, after a big one-sided trade settled in a previous block.
        (MockWETH weth2,, Pool pool2, RevenueHandler rh2) = _fresh();
        weth2.mint(address(this), 50_000 ether);
        pool2.swapWethToAleth(50_000 ether, 0);
        vm.roll(block.number + 1);
        uint256 got2 = rh2.melt();
        assertGt(got2, REVENUE, "melt clears at the new prevailing rate");
        assertEq(weth2.balanceOf(address(rh2)), 0, "all revenue melted");
    }
}
