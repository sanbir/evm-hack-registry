// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LoanManager.calcStableBorrowBalance
// passes the updated stable index first and the stored index second, the fix Folks Finance
// shipped in xchain-contracts commit 919b2ec (PR #220). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun.sol";

// Patch verification for finding 61079 (swapped indexes in calcStableBorrowBalance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61079-wrong-borrow-balance-calculation-in-the-getloanliquidity-fun_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61079PatchTest is Test {
    /// Same attack, patched LoanManager: the debt reads as the true 200, so borrow(80)
    /// fails the collateral check (150 < 200 + 80) and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        vm.warp(365 days + 1000);
        Exploit e = new Exploit();
        USD usd = e.usd();
        LoanManager loans = e.loans();
        assertEq(loans.debtOf(address(e)), 200 ether, "debt reads as the true 200");
        assertEq(loans.trueDebtOf(address(e)), 200 ether, "same as the reference order");

        vm.expectRevert(bytes("over"));
        e.run();

        // Nothing was drawn: the lender pool keeps its 200 USD and no debt was added.
        assertEq(usd.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(usd.balanceOf(address(loans)), 200 ether, "pool intact");
        (uint256 principal,,,) = loans.borrows(address(e));
        assertEq(principal, 100 ether, "principal unchanged");
        assertEq(loans.collateralValue(address(e)), 150 ether, "collateral unchanged");

        console2.log("patched debtOf (USD wei)");
        console2.log(loans.debtOf(address(e)));

        // The position is now correctly seen as underwater and can be liquidated.
        loans.liquidate(address(e));
        assertEq(loans.collateralValue(address(e)), 0, "liquidated");
    }

    /// Honest borrowers still work: a healthy stable loan can borrow up to its true headroom,
    /// one wei more is refused, a zero-rate loan owes exactly its principal, and a healthy
    /// loan cannot be liquidated.
    function test_patched_stableDebtAccruesAndBorrowsWithinHeadroom() public {
        USD usd = new USD();
        LoanManager loans = new LoanManager(usd, false);
        usd.mint(address(loans), 1000 ether);

        // 100 principal, a year at 100 percent, 300 of collateral: debt 200, headroom 100.
        loans.open(address(this), 100 ether, 300 ether, 1e18);
        assertEq(loans.debtOf(address(this)), 200 ether, "a year of interest doubles the debt");
        assertEq(loans.debtOf(address(this)), loans.trueDebtOf(address(this)), "matches updateLoanBorrowInterests order");

        vm.expectRevert(bytes("over"));
        loans.borrow(100 ether + 1);

        assertEq(loans.borrow(100 ether), 100 ether, "borrow up to the headroom");
        assertEq(usd.balanceOf(address(this)), 100 ether, "paid out");
        assertEq(usd.balanceOf(address(loans)), 900 ether, "pool");

        address healthy = address(0xA11CE);
        loans.open(healthy, 100 ether, 300 ether, 0);
        assertEq(loans.debtOf(healthy), 100 ether, "zero rate: debt is the principal");
        vm.expectRevert(abi.encodeWithSelector(OverCollateralizedLoan.selector, healthy));
        loans.liquidate(healthy);
    }
}
