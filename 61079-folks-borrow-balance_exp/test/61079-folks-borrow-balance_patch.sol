// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.getLoanLiquidity
// returns the borrow balance with the accrued interest (`principal + interest`) instead of
// the bare principal. In the real UserLoanLogic.calcStableBorrowBalance the interest was lost
// because calcBorrowBalance got the old and the new interest index swapped; Folks Finance's
// fix passes the updated index first. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and its attack.
import "../patch/src/test/61079-folks-borrow-balance.sol";

// Patch verification for finding 61079 (Immunefi Boost: Folks Finance 34122, wrong borrow
// balance calculation in getLoanLiquidity).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61079-folks-borrow-balance_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61079PatchTest is Test {
    /// Same attack, patched contract: the liquidity check sees principal plus interest
    /// (125), so the exploit's check for an under-reported borrow balance fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();

        e.attack();

        assertEq(v.getLoanLiquidity(), 125, "borrow balance includes the 25 accrued interest");
        assertEq(v.getLoanLiquidity(), v.principal() + v.interest(), "reported balance == principal + interest");
        assertFalse(e.success(), "borrow balance is not under-reported");
        console2.log("patched: borrow balance seen by getLoanLiquidity =", v.getLoanLiquidity());
    }

    /// The patched view still serves the liquidation check it feeds: the reported balance
    /// is never below the principal, and it is exactly what the loan owes, so a loan whose
    /// collateral covers the principal but not the interest is seen as liquidatable.
    function test_patched_borrowBalanceIncludesInterest() public {
        Vulnerable v = new Vulnerable();
        uint256 owed = v.principal() + v.interest();

        assertEq(v.principal(), 100, "principal unchanged");
        assertEq(v.interest(), 25, "interest unchanged");
        assertGe(v.getLoanLiquidity(), v.principal(), "balance never below principal");
        assertEq(v.getLoanLiquidity(), owed, "balance is what the loan owes");

        // prepareLiquidation reverts with OverCollateralizedLoan when
        // effectiveCollateralValue >= effectiveBorrowValue. Collateral worth 110 covers the
        // principal (100) but not the debt with interest (125).
        uint256 collateral = 110;
        assertLt(collateral, v.getLoanLiquidity(), "under-collateralised loan is liquidatable");
        assertGe(collateral, v.principal(), "the original code would have called it over-collateralised");
    }
}
