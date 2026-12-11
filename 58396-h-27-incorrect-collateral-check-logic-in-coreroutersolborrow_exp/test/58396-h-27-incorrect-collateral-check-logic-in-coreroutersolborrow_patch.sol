// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.borrow compares
// collateral with the hypothetical debt `borrowed` returned by
// getHypotheticalAccountLiquidityCollateral, as the Sherlock H-27 mitigation asks, instead of
// the index-rescaled `borrowAmount` that is 0 on a first borrow. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow.sol";

// Patch verification for finding 58396 (CoreRouter.borrow zeroes the collateral check on a
// first borrow). The control (the attack succeeds on the original code) is the PoC's own test,
// test/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58396PatchTest is Test {
    /// Same attack, patched router: 100 of collateral against a first borrow of 1000 fails the
    /// solvency check, so nothing leaves the reserve and no debt is booked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        LToken lToken = e.lToken();
        LendStorage lendStorage = e.lendStorage();
        CoreRouter router = e.vuln();
        assertEq(token.balanceOf(address(lToken)), 2000 ether, "setup: reserve");

        vm.expectRevert(bytes("Insufficient collateral"));
        e.run();

        // Nothing was borrowed: the suppliers' reserve is intact and no debt is recorded.
        assertEq(token.balanceOf(address(lToken)), 2000 ether, "reserve intact");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(router)), 0, "router holds nothing");
        assertEq(e.borrowedReceived(), 0, "no borrow received");
        LendStorage.BorrowMarketState memory rec = lendStorage.getBorrowBalance(address(e), address(lToken));
        assertEq(rec.amount, 0, "no debt booked");
        assertEq(rec.borrowIndex, 0, "no borrow record");
    }

    /// Honest borrowing still works: a first borrow covered by collateral succeeds, a later
    /// borrow in the same market (non-zero stored index) succeeds, an uncovered first borrow by
    /// another user reverts, and a borrow exactly equal to the collateral passes.
    function test_patched_collateralizedBorrowStillWorks() public {
        MiniToken token = new MiniToken();
        LToken lToken = new LToken(token);
        LendStorage lendStorage = new LendStorage();
        CoreRouter router = new CoreRouter(address(lendStorage));
        lendStorage.setUnderlyingTolToken(address(token), address(lToken));
        token.mint(address(lToken), 2000 ether);

        address alice = makeAddr("alice");
        lendStorage.addCollateral(alice, 1500 ether);

        // First borrow in the market, covered by collateral.
        vm.prank(alice);
        router.borrow(1000 ether, address(token));
        assertEq(token.balanceOf(alice), 1000 ether, "first borrow paid");
        assertEq(router.lastBorrowed(), 1000 ether, "checked debt");
        assertEq(router.lastCollateral(), 1500 ether, "checked collateral");
        LendStorage.BorrowMarketState memory rec = lendStorage.getBorrowBalance(alice, address(lToken));
        assertEq(rec.amount, 1000 ether, "debt booked");
        assertEq(rec.borrowIndex, 1e18, "index stored");

        // Second borrow in the same market (stored index is now non-zero). The PoC's simplified
        // liquidity helper prices only the new borrow, so 1000 against 1500 of collateral passes.
        vm.prank(alice);
        router.borrow(1000 ether, address(token));
        assertEq(token.balanceOf(alice), 2000 ether, "second borrow paid");
        rec = lendStorage.getBorrowBalance(alice, address(lToken));
        assertEq(rec.amount, 2000 ether, "principal accumulates");
        assertEq(token.balanceOf(address(lToken)), 0, "reserve lent out");

        // A different user with too little collateral is refused on a first borrow.
        token.mint(address(lToken), 1000 ether);
        address bob = makeAddr("bob");
        lendStorage.addCollateral(bob, 100 ether);
        vm.prank(bob);
        vm.expectRevert(bytes("Insufficient collateral"));
        router.borrow(1000 ether, address(token));
        assertEq(token.balanceOf(bob), 0, "bob got nothing");
        assertEq(token.balanceOf(address(lToken)), 1000 ether, "reserve kept");

        // At exactly his collateral, bob can borrow.
        vm.prank(bob);
        router.borrow(100 ether, address(token));
        assertEq(token.balanceOf(bob), 100 ether, "bob borrows within collateral");
    }
}
