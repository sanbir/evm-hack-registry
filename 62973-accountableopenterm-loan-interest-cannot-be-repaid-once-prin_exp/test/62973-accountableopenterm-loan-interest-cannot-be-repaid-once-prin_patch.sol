// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AccountableOpenTerm tracks the
// borrower's debt in debt shares valued at scaleFactor, as Accountable shipped (fix commits
// fce6961 / 8e53eba). borrow() mints shares, repay() burns them at the current scaleFactor and
// the loan is Repaid only when no shares are left. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin.sol";

// Patch verification for finding 62973 (AccountableOpenTerm interest unpayable once principal hits zero).
// The control (the interest is forgiven on the original code) is the PoC's own test,
// test/62973-accountableopenterm-loan-interest-cannot-be-repaid-once-prin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62973PatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    uint256 internal constant USDC_AMOUNT = 1_000_000e6;
    uint256 internal constant PRECISION = 1e36;

    MockUSDC internal usdc;
    AccountableVault internal vault;
    AccountableOpenTerm internal loan;

    /// Same contracts and rate as the Exploit, with this test as the borrower.
    function _deploy() internal {
        usdc = new MockUSDC();
        vault = new AccountableVault(usdc);
        loan = new AccountableOpenTerm(vault, usdc, address(this), uint256(75e33) / 180 days);
        usdc.mint(address(this), 10 * USDC_AMOUNT);
        usdc.approve(address(vault), type(uint256).max);
        usdc.approve(address(loan), type(uint256).max);
        vault.deposit(USDC_AMOUNT, ALICE);
    }

    function _debt() internal view returns (uint256) {
        return (loan.outstandingPrincipal() * loan.scaleFactor() + PRECISION - 1) / PRECISION;
    }

    /// Same run, patched loan: repaying exactly the principal no longer closes the loan, so the
    /// exploit's check that it flipped to Repaid fails and the run is rolled back. Replaying the
    /// same steps by hand shows the interest is still owed and is paid to the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AccountableOpenTerm eLoan = e.loan();
        AccountableVault eVault = e.vault();

        vm.expectRevert(bytes("flipped to Repaid"));
        e.run();

        assertEq(uint8(eLoan.loanState()), uint8(LoanState.Ongoing), "loan not closed");
        assertEq(eVault.totalAssets(), 0, "run rolled back");

        // The same sequence: deposit, borrow everything, 180 days of interest, repay the principal.
        _deploy();
        loan.borrow(USDC_AMOUNT);
        uint256 sf = loan.forceAccrue(180 days);
        assertGt(sf, PRECISION, "interest accrued");
        uint256 interest = loan.virtualInterestOn(USDC_AMOUNT);
        loan.repay(USDC_AMOUNT);

        // Principal back, but the loan stays open with the interest still owed.
        assertEq(uint8(loan.loanState()), uint8(LoanState.Ongoing), "still Ongoing after principal-only repay");
        assertGt(loan.outstandingPrincipal(), 0, "debt shares left");
        uint256 owed = _debt();
        assertApproxEqAbs(owed, interest, 2, "remaining debt == accrued interest (rounded up, in the LPs' favour)");
        assertEq(loan.sharePrice(), sf, "share price still marks the interest");
        console2.log("interest still owed after principal-only repay (USDC units)");
        console2.log(owed);

        // The borrower can (and must) pay it: then the loan closes and LPs get principal + interest.
        loan.repay(owed);
        assertEq(uint8(loan.loanState()), uint8(LoanState.Repaid), "Repaid once interest is paid");
        assertEq(loan.outstandingPrincipal(), 0, "no debt shares left");
        assertEq(vault.totalAssets(), USDC_AMOUNT + owed, "vault holds principal + interest");
        assertGt(loan.sharePrice(), PRECISION, "LPs realize the interest");
        console2.log("vault assets after full repay");
        console2.log(vault.totalAssets());
    }

    /// Honest flow: partial repayments reduce the debt at the current scaleFactor, an
    /// overpayment is capped to the debt, and the loan closes with principal + interest paid.
    function test_patched_partialAndFullRepayPayInterest() public {
        _deploy();
        loan.borrow(USDC_AMOUNT);
        assertEq(loan.outstandingPrincipal(), USDC_AMOUNT, "shares == assets at scaleFactor 1");
        loan.forceAccrue(180 days);
        uint256 debtBefore = _debt();
        assertEq(debtBefore, 1_075_000e6, "principal + 7.5% interest");

        loan.repay(400_000e6);
        assertEq(uint8(loan.loanState()), uint8(LoanState.Ongoing), "partial repay keeps loan open");
        assertApproxEqAbs(_debt(), debtBefore - 400_000e6, 1, "debt reduced by the payment");

        uint256 balBefore = usdc.balanceOf(address(this));
        uint256 rest = _debt();
        loan.repay(type(uint256).max); // overpay: only the debt is pulled
        assertEq(balBefore - usdc.balanceOf(address(this)), rest, "only the remaining debt pulled");
        assertEq(uint8(loan.loanState()), uint8(LoanState.Repaid), "Repaid");
        assertApproxEqAbs(vault.totalAssets(), debtBefore, 1, "vault got principal + interest");
        assertApproxEqAbs(loan.sharePrice(), 1.075e36, 1e24, "share price reflects 7.5% yield");

        vm.expectRevert(bytes("not ongoing"));
        loan.repay(1);
    }

    /// With no interest accrued, repaying the principal still closes the loan exactly.
    function test_patched_noInterestRepayCloses() public {
        _deploy();
        loan.borrow(USDC_AMOUNT);
        loan.repay(USDC_AMOUNT);
        assertEq(uint8(loan.loanState()), uint8(LoanState.Repaid), "Repaid");
        assertEq(loan.outstandingPrincipal(), 0, "no shares");
        assertEq(vault.totalAssets(), USDC_AMOUNT, "principal back");
        assertEq(loan.sharePrice(), PRECISION, "1:1 with no interest");
    }
}
