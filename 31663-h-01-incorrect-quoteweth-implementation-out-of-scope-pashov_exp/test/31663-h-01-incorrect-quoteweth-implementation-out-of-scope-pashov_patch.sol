// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UniswapPoolHelper.quoteWETH
// sizes neededWeth off the WETH reserve instead of the RDNT reserve, as Pashov H-01
// asks. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.sol";

// Patch verification for finding 31663 (quoteWETH multiplies the RDNT reserve).
// The control (the caller pays 10 WETH and receives 100 on the original code) is the
// PoC's own test, test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31663PatchTest is Test {
    /// Same run, patched helper: the quote for 10 LP is the fair 100 WETH. The caller
    /// brought the 10 WETH the buggy quote asked for, so the zap's pull reverts with
    /// "bal" and the pool keeps its WETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UniswapPoolHelper helper = e.helper();
        Asset weth = e.weth();

        vm.expectRevert(bytes("bal"));
        e.run();

        // The whole run was rolled back: nothing was released to the caller.
        assertEq(weth.balanceOf(address(e)), 0, "caller got nothing");
        assertEq(e.kept(), 0, "kept");
        assertEq(helper.quoted(), 0, "no quote stored");

        // The same state the run builds: 1000 WETH in the pool, 10 WETH in the caller.
        weth.mint(address(helper), 1_000 ether);
        weth.mint(address(this), 10 ether);
        uint256 lpAmount = e.LP_AMOUNT();
        uint256 quote = helper.quoteWETH(lpAmount);
        console2.log("patched quote", quote);
        assertEq(quote, 100 ether, "quote is the fair 100");
        assertEq(quote, helper.quoteFair(lpAmount), "quote == fair");

        // Paying the old 10 WETH no longer buys the 100 WETH share.
        vm.expectRevert(bytes("bal"));
        helper.zap(lpAmount);
        assertEq(weth.balanceOf(address(helper)), 1_000 ether, "pool keeps 1000 WETH");
        assertEq(weth.balanceOf(address(this)), 10 ether, "caller keeps only its own 10");
    }

    /// An honest zap through the patched helper charges exactly the WETH value of the LP
    /// it asks for: paying 100 for 10 LP releases 100, so the pool is not drained.
    function test_patched_zapChargesFairQuote() public {
        Asset weth = new Asset();
        UniswapPoolHelper helper = new UniswapPoolHelper(weth);
        weth.mint(address(helper), 1_000 ether);
        weth.mint(address(this), 100 ether);

        (uint256 charged, uint256 released) = helper.zap(10 ether);
        console2.log("charged", charged);
        console2.log("released", released);
        assertEq(charged, 100 ether, "charged the fair 100");
        assertEq(released, 100 ether, "released 100");
        assertEq(helper.quoted(), helper.fair(), "quote == fair");
        assertEq(weth.balanceOf(address(helper)), 1_000 ether, "pool unchanged");
        assertEq(weth.balanceOf(address(this)), 100 ether, "caller paid what it got");

        // The quote tracks the WETH reserve for other sizes too.
        assertEq(helper.quoteWETH(1 ether), 10 ether, "1 LP = 10 WETH");
        assertEq(helper.quoteWETH(100 ether), 1_000 ether, "all LP = whole WETH reserve");
        assertEq(helper.quoteWETH(0), 0, "zero LP");
    }
}
