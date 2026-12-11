// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool._repay clears
// rawInsuredBalance and isInsured whenever rawDebtBalance reaches 0, as RAAC's later
// LendingPool does. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/66182-h-20-users-can-avoid-insurance-fee-when-reborrowing-debt-pas.sol";

// Patch verification for finding 66182 (isInsured survives a full repay).
// The control (the reborrow skips the fee on the original code) is the PoC's own test,
// test/66182-h-20-users-can-avoid-insurance-fee-when-reborrowing-debt-pas_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66182PatchTest is Test {
    uint256 internal constant PRINCIPAL = 10_000 ether;
    uint256 internal constant FEE = 100 ether;

    /// Same run, patched pool: the full repay clears isInsured, so the second borrow asks
    /// for the 100-token fee again. The borrower spent its only 100 on the first fee, the
    /// fee transferFrom underflows and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        DebtToken token = e.token();
        address insurance = address(e.insurance());
        address borrower = address(e.borrower());

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Nothing happened: no loan without a fee, the pool keeps its 20,000.
        (uint256 debt, uint256 insured, bool flag) = pool.position();
        assertEq(debt, 0, "no debt");
        assertEq(insured, 0, "no insured balance");
        assertFalse(flag, "not insured");
        assertEq(pool.feesCharged(), 0, "no fee booked");
        assertEq(token.balanceOf(address(pool)), 2 * PRINCIPAL, "pool keeps its principal");
        assertEq(token.balanceOf(borrower), FEE, "borrower keeps only its fee money");
        assertEq(token.balanceOf(insurance), 0, "vault untouched");

        // The same borrow / full repay / borrow sequence, on a patched pool built exactly as
        // the exploit builds it (clearFlagOnFullRepay = false), with a borrower that can pay:
        // both loans are charged.
        (DebtToken t, address ins, LendingPool p, Borrower b) = _market(false, 2 * FEE);
        b.borrow(p, PRINCIPAL);
        b.repay(p, PRINCIPAL);
        (, , bool cleared) = p.position();
        assertFalse(cleared, "full repay clears isInsured");
        b.borrow(p, PRINCIPAL);

        (debt, insured, flag) = p.position();
        assertEq(p.feesCharged(), 2, "two fees");
        assertEq(t.balanceOf(ins), 2 * FEE, "vault holds 200");
        assertEq(debt, PRINCIPAL, "second loan");
        assertEq(insured, PRINCIPAL, "second loan is insured in full");
        assertTrue(flag, "insured again");
        console2.log("patched vault after two loans (tokens)", t.balanceOf(ins) / 1 ether);
    }

    /// Insurance still covers an open position: a partial repay keeps the flag and caps the
    /// insured balance, a top-up borrow while insured pays nothing extra, and only a repay
    /// down to zero ends the insurance.
    function test_patched_partialRepayKeepsInsurance() public {
        (DebtToken t, address ins, LendingPool p, Borrower b) = _market(false, 2 * FEE);

        b.borrow(p, PRINCIPAL);
        assertEq(t.balanceOf(ins), FEE, "first fee");

        b.repay(p, 4_000 ether);
        (uint256 debt, uint256 insured, bool flag) = p.position();
        assertEq(debt, 6_000 ether, "debt after partial repay");
        assertEq(insured, 6_000 ether, "insured capped to debt");
        assertTrue(flag, "still insured with debt open");

        b.borrow(p, 2_000 ether);
        assertEq(p.feesCharged(), 1, "top-up while insured: no new fee");

        b.repay(p, 8_000 ether);
        (debt, insured, flag) = p.position();
        assertEq(debt, 0, "repaid in full");
        assertEq(insured, 0, "insured balance cleared");
        assertFalse(flag, "insurance ended");

        b.borrow(p, 1_000 ether);
        assertEq(p.feesCharged(), 2, "new loan insures again");
        assertEq(t.balanceOf(ins), FEE + 10 ether, "1 percent of 1,000");
    }

    function _market(bool clearFlag, uint256 feeMoney)
        internal
        returns (DebtToken t, address ins, LendingPool p, Borrower b)
    {
        t = new DebtToken();
        ins = address(new InsuranceVault());
        p = new LendingPool(t, ins, clearFlag);
        b = new Borrower();
        t.mint(address(p), 2 * PRINCIPAL);
        t.mint(address(b), feeMoney);
        b.approve(t, address(p), type(uint256).max);
    }
}
