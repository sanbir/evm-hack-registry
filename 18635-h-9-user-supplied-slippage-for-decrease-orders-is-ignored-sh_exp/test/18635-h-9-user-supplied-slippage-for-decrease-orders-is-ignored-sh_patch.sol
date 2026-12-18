// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DecreaseOrderHandler.executeDecrease
// now requires the swap output to be at least the order's minOutputAmount before it pays the
// trader, the check GMX added to DecreaseOrderUtils (commit b6ce3c3). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.sol";

// Patch verification for finding 18635 (GMX decrease orders ignore the user's minOutputAmount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh_exp.sol.
//
// Run offline: cd 18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh_exp && forge test --offline -vv
contract Finding18635PatchTest is Test {
    uint256 constant RESERVE = 99_000 ether;
    uint256 constant USER_IN = 1_000 ether;
    uint256 constant USER_MIN = 900 ether;

    /// Same attack, patched handler: the sandwiched profit decrease fills at 248.74 USDC, below
    /// the trader's 900 floor, so executeDecrease reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 col = e.col();
        Erc20 pnl = e.pnl();
        address handler = address(e.handler());
        address trader = e.TRADER();

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        e.run();

        // The trader was never paid a short fill, and the handler still holds both decrease inputs.
        assertEq(col.balanceOf(trader), 0, "trader got no short USDC fill");
        assertEq(pnl.balanceOf(trader), 0, "trader got no short WETH fill");
        assertEq(pnl.balanceOf(handler), USER_IN, "handler keeps the 1000 WETH profit");
        assertEq(col.balanceOf(handler), USER_IN, "handler keeps the 1000 USDC collateral");
        // The searcher extracted nothing: its balances and both pools are back where they started.
        assertEq(pnl.balanceOf(address(e)), 99_000 ether, "searcher WETH unchanged");
        assertEq(col.balanceOf(address(e)), 99_000 ether, "searcher USDC unchanged");
        assertEq(e.poolA().reserve0(), RESERVE, "profit pool USDC reserve intact");
        assertEq(e.poolA().reserve1(), RESERVE, "profit pool WETH reserve intact");
        assertEq(e.pnlProfit(), 0, "no WETH profit recorded");
        assertEq(e.profitReceived(), 0, "no profit fill recorded");
    }

    /// The second audited site: a sandwiched collateral-to-pnl decrease also reverts.
    function test_patched_collateralSwapBelowFloorReverts() public {
        Exploit e = new Exploit();
        Erc20 col = e.col();
        Erc20 pnl = e.pnl();
        SpotPool poolB = e.poolB();
        DecreaseOrderHandler handler = e.handler();
        address trader = e.TRADER();

        // Searcher front-runs with 99,000 USDC into the collateral swap pool.
        col.mint(address(this), 99_000 ether);
        col.approve(address(poolB), type(uint256).max);
        poolB.swapExactIn(address(col), 99_000 ether, 0, address(this));
        uint256 quoted = poolB.quote(address(col), USER_IN);
        console2.log("sandwiched collateral quote", quoted);
        assertEq(quoted, 248743718592964824120, "same short quote as the PoC");

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        handler.executeDecrease(DecreaseOrder({receiver: trader, amountIn: USER_IN, minOutputAmount: USER_MIN, swapType: 2}));

        assertEq(pnl.balanceOf(trader), 0, "trader not paid a short WETH fill");
        assertEq(col.balanceOf(address(handler)), USER_IN, "handler keeps the 1000 USDC");
    }

    /// Honest decreases still fill: at the untouched pools both swaps pay the fair 990, and a
    /// floor equal to the fill passes while one wei above it reverts.
    function test_patched_unsandwichedDecreasesPayTrader() public {
        Exploit e = new Exploit();
        Erc20 col = e.col();
        Erc20 pnl = e.pnl();
        DecreaseOrderHandler handler = e.handler();
        address trader = e.TRADER();

        uint256 paidCol = handler.executeDecrease(
            DecreaseOrder({receiver: trader, amountIn: USER_IN, minOutputAmount: USER_MIN, swapType: 1})
        );
        uint256 paidPnl = handler.executeDecrease(
            DecreaseOrder({receiver: trader, amountIn: USER_IN, minOutputAmount: USER_MIN, swapType: 2})
        );
        console2.log("profit decrease paid", paidCol);
        console2.log("collateral decrease paid", paidPnl);
        assertEq(paidCol, 990 ether, "fair USDC fill");
        assertEq(paidPnl, 990 ether, "fair WETH fill");
        assertEq(col.balanceOf(trader), 990 ether, "trader received USDC");
        assertEq(pnl.balanceOf(trader), 990 ether, "trader received WETH");
        assertEq(handler.lastPaid(), 990 ether, "lastPaid recorded");

        // Floor boundary on a fresh deployment: exactly the quote passes, one wei more reverts.
        Exploit f = new Exploit();
        DecreaseOrderHandler h2 = f.handler();
        uint256 q = f.poolA().quote(address(f.pnl()), USER_IN);
        vm.expectRevert(bytes("InsufficientOutputAmount"));
        h2.executeDecrease(DecreaseOrder({receiver: trader, amountIn: USER_IN, minOutputAmount: q + 1, swapType: 1}));
        assertEq(
            h2.executeDecrease(DecreaseOrder({receiver: trader, amountIn: USER_IN, minOutputAmount: q, swapType: 1})),
            q,
            "floor equal to the fill is accepted"
        );
    }
}
