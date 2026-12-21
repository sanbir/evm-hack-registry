// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NetworkMiddleware.coverage
// returns min(slashableCollateral, current delegation), the fix CAP Labs shipped in
// PR #115. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/61537-discrepancy-between-health-calculation-and-slashable-collate.sol";

// Patch verification for finding 61537 (coverage counts collateral slashTimestamp will not seize).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61537-discrepancy-between-health-calculation-and-slashable-collate_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61537PatchTest is Test {
    /// Same attack, patched middleware: coverage returns 100 instead of 1100, so the
    /// exploit's health check reverts and the rescue cannot hide the undercollateralized loan.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NetworkMiddleware middleware = e.middleware();
        MockToken usd = e.usd();
        MockToken col = e.col();

        vm.expectRevert(bytes("health counts the rescue deposit"));
        e.run();

        // The run was rolled back: no loan, no collateral moved, no bad debt booked.
        assertEq(usd.balanceOf(address(e)), 0, "borrower holds no USD");
        assertEq(col.balanceOf(address(e)), 0, "no collateral minted");
        assertEq(col.balanceOf(address(middleware)), 0, "middleware holds no collateral");
        assertEq(middleware.debt(address(e)), 0, "no debt booked");
        assertEq(middleware.badDebtBooked(), 0, "no bad debt booked");
        assertEq(e.covered(), 0, "coverage not stored");
        assertEq(e.badDebt(), 0, "bad debt not stored");
    }

    /// Honest path: previous-epoch collateral still backs a matching borrow, coverage
    /// equals slashable, and a same-timestamp top-up does not raise health above what
    /// liquidation can seize. The unslashable top-up can still be withdrawn.
    function test_patched_coverageMatchesSlashableAndHonestLiquidation() public {
        MockToken col = new MockToken("col");
        MockToken usd = new MockToken("USD");
        NetworkMiddleware middleware = new NetworkMiddleware(col, usd);
        address agent = address(this);

        col.mint(agent, 1100 ether);
        middleware.delegate(agent, 100 ether, uint48(block.timestamp - 1));
        // Before a borrow, slashTimestamp is the previous epoch start, so a deposit
        // stamped at that same second is not yet slashable. Borrowing sets lastBorrow
        // to now, and the previous-epoch deposit then counts for both views.
        middleware.borrow(agent, 100 ether);
        assertEq(usd.balanceOf(agent), 100 ether, "honest borrow paid");
        assertEq(middleware.coverage(agent), 100 ether, "coverage after borrow");
        assertEq(middleware.slashableCollateral(agent), 100 ether, "slashable after borrow");

        middleware.delegate(agent, 1000 ether, uint48(block.timestamp));
        assertEq(middleware.slashableCollateral(agent), 100 ether, "fresh deposit not slashable");
        assertEq(middleware.coverage(agent), 100 ether, "health capped at slashable");

        uint256 badDebt = middleware.liquidate(agent);
        assertEq(badDebt, 0, "slashable collateral covers the honest debt");
        assertEq(middleware.badDebtBooked(), 0, "no bad debt");
        assertEq(middleware.debt(agent), 0, "debt cleared");

        uint256 beforeWithdraw = col.balanceOf(agent);
        middleware.withdrawUnslashable(agent, agent);
        assertEq(col.balanceOf(agent) - beforeWithdraw, 1000 ether, "unslashable top-up returned");
        assertEq(col.balanceOf(address(middleware)), 100 ether, "seized 100 stays in the middleware");
    }
}
