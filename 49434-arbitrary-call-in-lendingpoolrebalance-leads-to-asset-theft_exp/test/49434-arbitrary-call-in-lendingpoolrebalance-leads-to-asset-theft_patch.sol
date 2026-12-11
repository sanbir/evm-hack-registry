// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.reBalance no longer
// takes caller-supplied `_swapData`. It calls UniswapIntegration.swap() itself, with the pool
// as recipient, counts what actually arrived and checks it against a `minAmountOut` floor
// (MixBytes' recommendation for finding 49434). Everything else is the vulnerable file; the
// Exploit only reaches the old reBalance selector through an interface.
import "../patch/src/test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.sol";

// Patch verification for finding 49434 (arbitrary call in LendingPool.reBalance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft_exp.sol.
//
// Run offline: forge test --offline -vv
contract ArbitraryCallRebalancePatchTest is Test {
    /// Same attack, patched pool: the quoteExactInput calldata is rejected, run() reverts
    /// and the supplied WETH stays in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token weth = e.weth();
        LendingPool pool = e.pool();
        // Supplier liquidity already in the pool before the attack.
        weth.mint(address(pool), 5 ether);

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(weth.balanceOf(address(pool)), 5 ether, "pool keeps the supplied WETH");
        assertEq(weth.balanceOf(address(e.uni())), 0, "nothing stuck in the integration");
        assertEq(weth.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(weth.balanceOf(address(e)), 0, "exploit contract got nothing");
    }

    /// The fixed reBalance itself cannot be used to strand tokens: whatever the caller
    /// passes, swap() pays the pool, so a following direct swap() finds nothing to take.
    function test_patched_rebalanceLeavesNothingInIntegration() public {
        Exploit e = new Exploit();
        Token weth = e.weth();
        LendingPool pool = e.pool();
        UniswapIntegration uni = e.uni();
        weth.mint(address(pool), 5 ether);

        address attacker = address(0xBEEF);
        vm.prank(attacker);
        pool.reBalance(address(weth), address(weth), attacker, 5 ether, false, 0);
        assertEq(weth.balanceOf(address(uni)), 0, "integration holds nothing after reBalance");
        assertEq(weth.balanceOf(address(pool)), 5 ether, "the swap output came back to the pool");
        assertEq(pool.decodedOut(), 5 ether, "amount out is what arrived");

        vm.prank(attacker);
        vm.expectRevert(bytes("bal"));
        uni.swap(address(weth), attacker, 5 ether);
        assertEq(weth.balanceOf(attacker), 0, "attacker got nothing");
    }

    /// An honest rebalance still works: 5 WETH goes to the integration, 5 DAI comes back to
    /// the pool, and an output below the slippage floor reverts.
    function test_patched_rebalanceSwapsWithSlippageFloor() public {
        Token weth = new Token("WETH");
        Token dai = new Token("DAI");
        UniswapIntegration uni = new UniswapIntegration();
        LendingPool pool = new LendingPool(weth, uni);
        weth.mint(address(pool), 10 ether);
        dai.mint(address(uni), 100 ether); // integration liquidity in the output token

        vm.expectRevert(bytes("slippage"));
        pool.reBalance(address(weth), address(dai), address(this), 5 ether, false, 6 ether);

        pool.reBalance(address(weth), address(dai), address(this), 5 ether, false, 5 ether);
        assertEq(pool.decodedOut(), 5 ether, "amount out recorded");
        assertEq(dai.balanceOf(address(pool)), 5 ether, "pool received DAI");
        assertEq(weth.balanceOf(address(pool)), 5 ether, "pool sent 5 of its 10 WETH");
        assertEq(weth.balanceOf(address(uni)), 5 ether, "integration received the WETH");
    }
}
