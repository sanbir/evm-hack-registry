// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: init() uses checkDeviation, the modifier deposit() already has.
// Exploit and the rest of the file are unchanged.
import "../patch/src/test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.sol";

// The control (the sandwich succeeds on the original code) is the PoC's own test,
// test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re_exp.sol.
//
// Run from this folder: forge test --offline -vv
contract TalosInitSlippagePatchTest is Test {
    /// Same attack, patched init: checkDeviation reverts, so nothing is minted
    /// and the pool extracts nothing.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MockERC20 t0 = exp.token0();
        MockERC20 t1 = exp.token1();
        MockPool pool = exp.pool();
        TalosBaseStrategy strategy = exp.strategy();

        assertEq(t0.balanceOf(address(exp)), 100 ether, "setup T0");
        assertEq(t1.balanceOf(address(exp)), 100 ether, "setup T1");
        assertEq(t0.balanceOf(address(pool)), 0, "setup pool empty");

        vm.expectRevert(bytes("deviation"));
        exp.run();

        assertEq(exp.extractedT0(), 0, "no T0 recorded");
        assertEq(exp.extractedT1(), 0, "no T1 recorded");
        assertEq(exp.userShares(), 0, "no shares recorded");
        assertEq(t0.balanceOf(address(exp)), 100 ether, "user keeps 100 T0");
        assertEq(t1.balanceOf(address(exp)), 100 ether, "user keeps 100 T1");
        assertEq(t0.balanceOf(address(pool)), 0, "pool extracted 0 T0");
        assertEq(t1.balanceOf(address(pool)), 0, "pool extracted 0 T1");
        assertEq(strategy.balanceOf(address(exp)), 0, "no shares minted");
        assertEq(strategy.totalSupply(), 0, "supply unchanged");
        assertEq(strategy.liquidity(), 0, "no position liquidity");
        assertEq(strategy.tokenId(), 0, "no position id");
    }

    /// An honest init inside the TWAP band still mints the full deposit.
    /// Spot 100 ticks from the TWAP is the edge of maxTwapDeviation and must pass.
    function test_patched_initAtFairPriceKeepsDeposit() public {
        MockERC20 t0 = new MockERC20("T0", "T0");
        MockERC20 t1 = new MockERC20("T1", "T1");
        MockPool pool = new MockPool();
        MockNPM npm = new MockNPM(pool, t0, t1);
        TalosOptimizer opt = new TalosOptimizer();
        TalosBaseStrategy strategy = new TalosBaseStrategy(npm, pool, t0, t1, opt);

        pool.setTwap(0);
        pool.setSpot(0);
        t0.mint(address(this), 100 ether);
        t1.mint(address(this), 100 ether);
        t0.approve(address(strategy), 100 ether);
        t1.approve(address(strategy), 100 ether);

        (uint256 shares, uint256 amount0, uint256 amount1) =
            strategy.init(100 ether, 100 ether, address(this));

        assertEq(shares, 200 ether, "full liquidity as shares");
        assertEq(amount0, 100 ether, "amount0 used");
        assertEq(amount1, 100 ether, "amount1 used");
        assertEq(strategy.balanceOf(address(this)), 200 ether, "receiver credited");
        assertEq(strategy.totalSupply(), 200 ether, "supply");
        assertEq(strategy.liquidity(), 200 ether, "position liquidity");
        assertEq(strategy.tokenId(), 1, "position minted");
        assertEq(t0.balanceOf(address(npm)), 100 ether, "position holds T0");
        assertEq(t1.balanceOf(address(npm)), 100 ether, "position holds T1");
        assertEq(t0.balanceOf(address(pool)), 0, "pool extracted 0 T0");
        assertEq(t1.balanceOf(address(pool)), 0, "pool extracted 0 T1");
        assertEq(t0.balanceOf(address(this)), 0, "user paid T0");
        assertEq(t1.balanceOf(address(this)), 0, "user paid T1");

        MockERC20 e0 = new MockERC20("T0", "T0");
        MockERC20 e1 = new MockERC20("T1", "T1");
        MockPool edgePool = new MockPool();
        MockNPM edgeNpm = new MockNPM(edgePool, e0, e1);
        TalosBaseStrategy edge = new TalosBaseStrategy(edgeNpm, edgePool, e0, e1, opt);
        edgePool.setTwap(0);
        edgePool.setSpot(100);
        e0.mint(address(this), 100 ether);
        e1.mint(address(this), 100 ether);
        e0.approve(address(edge), 100 ether);
        e1.approve(address(edge), 100 ether);

        (uint256 edgeShares,,) = edge.init(100 ether, 100 ether, address(this));
        assertEq(edgeShares, 200 ether, "100-tick band still inits");
        assertEq(e0.balanceOf(address(edgePool)), 0, "no extraction inside the band");
        assertEq(e1.balanceOf(address(edgePool)), 0, "no extraction inside the band");
        assertEq(e0.balanceOf(address(edgeNpm)), 100 ether, "edge position holds T0");
    }
}
