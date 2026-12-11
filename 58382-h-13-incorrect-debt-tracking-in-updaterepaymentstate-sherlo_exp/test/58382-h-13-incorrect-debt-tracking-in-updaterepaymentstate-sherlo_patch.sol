// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter.updateRepaymentState
// removes the borrowed asset only when the repaid row was the last cross-chain row AND no
// same-chain principal remains. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/58382-h-13-incorrect-debt-tracking-in-updaterepaymentstate-sherlo.sol";

// Patch verification for finding 58382 (LEND H-13, _updateRepaymentState clears the
// borrowed-asset flag while same-chain debt remains).
// The control (the flag is cleared and 250 of collateral is released on the original code)
// is the PoC's own test, test/58382-h-13-incorrect-debt-tracking-in-updaterepaymentstate-sherlo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58382PatchTest is Test {
    address internal constant BORROWER = address(0xB0B0);
    address internal constant UNDERLYING = address(0xA55E7);

    function _row(uint256 principle) internal pure returns (LendBook.Borrow memory) {
        return LendBook.Borrow({
            srcEid: 1, destEid: 2, principle: principle, borrowedlToken: address(0x1701), srcToken: UNDERLYING
        });
    }

    /// Same run, patched router: the full cross-chain repay keeps the borrowed-asset flag
    /// because 250 of same-chain principal is still owed, so tracked debt stays 250, the
    /// collateral check releases nothing and the run's `require(tracked == 0)` reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        LendBook book = e.book();
        CrossChainRouter router = e.router();

        vm.expectRevert(bytes("books say zero"));
        e.run();

        // The run was rolled back: the borrower received nothing.
        assertEq(usd.balanceOf(address(this)), 0, "borrower got no collateral");

        // The same state and calls without the exploit's final checks: the flag stays,
        // tracked debt equals the 250 still owed, and the collateral stays in the book.
        book.addCollateral(BORROWER, UNDERLYING, _row(100e18), 250e18, 250e18);
        router.updateRepaymentState(BORROWER, UNDERLYING, 100e18, 100e18, 0);
        assertEq(book.getCrossChainCollaterals(BORROWER, UNDERLYING).length, 0, "cross-chain row removed");
        assertTrue(book.borrowedAssetListed(BORROWER), "flag kept");
        assertEq(router.trackedDebt(), 250e18, "tracked 250");
        assertEq(router.fairDebt(), 250e18, "fair 250");
        uint256 released = book.releaseIfUnlisted(BORROWER, address(this));
        assertEq(released, 0, "nothing released");
        assertEq(book.collateralOf(BORROWER), 250e18, "collateral stays");
        assertEq(usd.balanceOf(address(this)), 0, "borrower still has nothing");
        console2.log("patched tracked debt", router.trackedDebt());
        console2.log("patched released", released);
    }

    /// Honest borrower with only a cross-chain debt: the full repay still clears the flag,
    /// so the collateral is released, and the removed row is gone.
    function test_patched_fullRepayOfLastDebtReleasesCollateral() public {
        Usd usd = new Usd();
        LendBook book = new LendBook(usd);
        CrossChainRouter router = new CrossChainRouter(book);

        book.addCollateral(BORROWER, UNDERLYING, _row(100e18), 0, 250e18);
        router.updateRepaymentState(BORROWER, UNDERLYING, 100e18, 100e18, 0);

        assertEq(book.getCrossChainCollaterals(BORROWER, UNDERLYING).length, 0, "row removed");
        assertFalse(book.borrowedAssetListed(BORROWER), "flag cleared: no debt left");
        assertEq(router.trackedDebt(), 0, "tracked 0");
        assertEq(router.fairDebt(), 0, "fair 0");
        uint256 released = book.releaseIfUnlisted(BORROWER, address(this));
        assertEq(released, 250e18, "collateral released");
        assertEq(usd.balanceOf(address(this)), 250e18, "borrower got the collateral back");
    }

    /// Partial repay and a second cross-chain row: the flag is kept while any debt remains.
    function test_patched_flagKeptWhileCrossChainDebtRemains() public {
        Usd usd = new Usd();
        LendBook book = new LendBook(usd);
        CrossChainRouter router = new CrossChainRouter(book);

        book.addCollateral(BORROWER, UNDERLYING, _row(100e18), 0, 250e18);
        // Partial repay: no cleanup branch.
        router.updateRepaymentState(BORROWER, UNDERLYING, 40e18, 100e18, 0);
        assertTrue(book.borrowedAssetListed(BORROWER), "partial repay keeps the flag");
        assertEq(book.getCrossChainCollaterals(BORROWER, UNDERLYING).length, 1, "row kept");

        // Two cross-chain rows: repaying one in full keeps the flag (snapshot length is 2).
        book.addCollateral(BORROWER, UNDERLYING, _row(50e18), 0, 250e18);
        router.updateRepaymentState(BORROWER, UNDERLYING, 100e18, 100e18, 0);
        assertTrue(book.borrowedAssetListed(BORROWER), "one cross-chain row left");
        assertEq(book.getCrossChainCollaterals(BORROWER, UNDERLYING).length, 1, "one row left");
        assertEq(book.releaseIfUnlisted(BORROWER, address(this)), 0, "nothing released");

        // Repaying the last row clears it.
        router.updateRepaymentState(BORROWER, UNDERLYING, 50e18, 50e18, 0);
        assertFalse(book.borrowedAssetListed(BORROWER), "last debt repaid");
        assertEq(book.releaseIfUnlisted(BORROWER, address(this)), 250e18, "collateral released");
    }
}
