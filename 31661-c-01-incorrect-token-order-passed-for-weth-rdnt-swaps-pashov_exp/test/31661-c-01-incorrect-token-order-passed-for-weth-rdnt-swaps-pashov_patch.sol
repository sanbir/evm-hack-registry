// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): swapWethToRdnt passes WETH as
// tokenIn and RDNT as tokenOut, the order Pashov's C-01 recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov.sol";

// Patch verification for finding 31661 (Radiant C-01, reversed token order in
// BalancerPoolHelper.swapWethToRdnt). The control (the attack succeeds on the original code)
// is the PoC's own test, test/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract ReversedRdntSwapPatchTest is Test {
    uint256 internal constant AMOUNT = 100 ether;

    /// Same attack, patched helper: the swap now spends WETH. The helper holds none and the
    /// caller sent none, so the WETH transfer underflows and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Erc20 weth = exp.weth();
        Erc20 rdnt = exp.rdnt();
        BalancerPoolHelper helper = exp.helper();
        address pool = address(exp.pool());

        vm.expectRevert(stdError.arithmeticError);
        exp.run();

        // The RDNT inventory is not sold and no WETH leaves the pool.
        assertEq(rdnt.balanceOf(address(helper)), AMOUNT, "RDNT inventory untouched");
        assertEq(weth.balanceOf(address(exp)), 0, "caller received no WETH");
        assertEq(weth.balanceOf(pool), 1000 ether, "pool keeps its WETH");
        assertEq(rdnt.balanceOf(pool), 1000 ether, "pool RDNT unchanged");
        assertEq(helper.spentRdnt(), 0, "no swap recorded");
        assertEq(helper.wethOut(), 0, "nothing paid out");
    }

    /// The patched swap does what its name says: WETH handed to the helper goes into the pool
    /// and the caller receives RDNT. The helper's RDNT inventory is not touched.
    function test_patched_swapWethToRdntPaysRdnt() public {
        Erc20 weth = new Erc20("WETH");
        Erc20 rdnt = new Erc20("RDNT");
        BalancerPool pool = new BalancerPool();
        BalancerPoolHelper helper = new BalancerPoolHelper(address(rdnt), address(weth), address(pool));
        weth.mint(address(pool), 1000 ether);
        rdnt.mint(address(pool), 1000 ether);
        rdnt.mint(address(helper), AMOUNT); // existing RDNT inventory
        weth.mint(address(helper), 40 ether); // WETH delivered for this swap

        uint256 out = helper.swapWethToRdnt(40 ether, 40 ether);

        assertEq(out, 40 ether, "RDNT out");
        assertEq(rdnt.balanceOf(address(this)), 40 ether, "caller received RDNT");
        assertEq(weth.balanceOf(address(this)), 0, "caller received no WETH");
        assertEq(weth.balanceOf(address(helper)), 0, "WETH was the input");
        assertEq(rdnt.balanceOf(address(helper)), AMOUNT, "RDNT inventory untouched");
        assertEq(weth.balanceOf(address(pool)), 1040 ether, "pool received WETH");
        assertEq(rdnt.balanceOf(address(pool)), 960 ether, "pool paid RDNT");

        // The slippage floor still applies to the corrected swap.
        weth.mint(address(helper), 10 ether);
        vm.expectRevert(bytes("slippage"));
        helper.swapWethToRdnt(10 ether, 10 ether + 1);
    }
}
