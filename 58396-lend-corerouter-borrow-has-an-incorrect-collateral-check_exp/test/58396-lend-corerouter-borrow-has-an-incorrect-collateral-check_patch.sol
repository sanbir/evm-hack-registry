// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.borrow() checks
// `collateral >= borrowed` (the hypothetical debt from getHypotheticalAccountLiquidityCollateral)
// instead of the index-rescaled `borrowAmount` that was 0 on a first borrow. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58396-lend-corerouter-borrow-has-an-incorrect-collateral-check.sol";

// Patch verification for finding 58396 (Lend-V2 H-27, CoreRouter.borrow() collateral check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58396-lend-corerouter-borrow-has-an-incorrect-collateral-check_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58396PatchTest is Test {
    /// Same attack, patched CoreRouter: the first borrow of 1000e18 against 100e18 of
    /// collateral fails the solvency check, so nothing leaves the reserve.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        LToken lToken = e.lToken();
        LendStorage ls = e.lendStorage();
        CoreRouter router = e.vuln();
        assertEq(token.balanceOf(address(lToken)), 2000 ether, "setup: honest reserve");

        vm.expectRevert(bytes("Insufficient collateral"));
        e.run();

        // The harm did not happen: reserve intact, attacker got nothing, no debt booked.
        assertEq(token.balanceOf(address(lToken)), 2000 ether, "reserve keeps 2000e18");
        assertEq(token.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(token.balanceOf(address(router)), 0, "router holds nothing");
        assertEq(e.borrowedReceived(), 0, "no borrow recorded by the exploit");
        LendStorage.BorrowMarketState memory b = ls.getBorrowBalance(address(e), address(lToken));
        assertEq(b.amount, 0, "no debt booked");
        assertEq(b.borrowIndex, 0, "no borrow index booked");
    }

    function _market() internal returns (MiniToken token, LToken lToken, LendStorage ls, CoreRouter router) {
        token = new MiniToken();
        lToken = new LToken(token);
        ls = new LendStorage();
        router = new CoreRouter(address(ls));
        ls.setUnderlyingTolToken(address(token), address(lToken));
        token.mint(address(lToken), 2000 ether);
    }

    /// Honest first borrows within collateral still work, up to exactly the collateral
    /// value; one wei more is refused.
    function test_patched_collateralizedFirstBorrowWorks() public {
        (MiniToken token, LToken lToken, LendStorage ls, CoreRouter router) = _market();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        ls.addCollateral(alice, 100 ether);
        ls.addCollateral(bob, 100 ether);

        vm.prank(alice);
        router.borrow(80 ether, address(token));
        assertEq(token.balanceOf(alice), 80 ether, "alice receives her 80e18");
        LendStorage.BorrowMarketState memory a = ls.getBorrowBalance(alice, address(lToken));
        assertEq(a.amount, 80 ether, "alice's debt booked");
        assertEq(a.borrowIndex, 1e18, "alice's borrow index booked");

        vm.prank(bob);
        router.borrow(100 ether, address(token));
        assertEq(token.balanceOf(bob), 100 ether, "borrow equal to collateral is allowed");

        address carol = makeAddr("carol");
        ls.addCollateral(carol, 100 ether);
        vm.prank(carol);
        vm.expectRevert(bytes("Insufficient collateral"));
        router.borrow(100 ether + 1, address(token));

        assertEq(token.balanceOf(address(lToken)), 2000 ether - 180 ether, "reserve paid out only the backed borrows");
    }

    /// The existing-borrower branch (currentBorrow.borrowIndex != 0) still works: a second
    /// borrow is checked against `borrowed` and adds to the recorded principal.
    function test_patched_repeatBorrowerStillChecked() public {
        (MiniToken token, LToken lToken, LendStorage ls, CoreRouter router) = _market();
        address alice = makeAddr("alice");
        ls.addCollateral(alice, 100 ether);

        vm.startPrank(alice);
        router.borrow(50 ether, address(token));
        router.borrow(30 ether, address(token));
        vm.expectRevert(bytes("Insufficient collateral"));
        router.borrow(1000 ether, address(token));
        vm.stopPrank();

        assertEq(token.balanceOf(alice), 80 ether, "alice received 50e18 + 30e18");
        LendStorage.BorrowMarketState memory a = ls.getBorrowBalance(alice, address(lToken));
        assertEq(a.amount, 80 ether, "principal rescaled and increased to 80e18");
        assertEq(a.borrowIndex, 1e18, "borrow index kept");
    }
}
