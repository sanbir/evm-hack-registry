// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DebtToken.burn reads the
// current usage index, converts the repayment to scaled units with it and burns those
// scaled units. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod.sol";

// Patch verification for finding 57193 (DebtToken.burn burns the unscaled repayment).
// The control (121 of debt cleared by a 110 repayment on the original code) is the PoC's
// own test, test/57193-incorrect-debt-scaling-leading-to-protocol-solvency-risk-cod_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57193PatchTest is Test {
    uint256 internal constant RAY = 1e27;
    address internal constant BORROWER = address(uint160(0xB0B0));

    /// Same run, patched DebtToken: repaying 110 at index 1.1 burns 100 scaled units, so
    /// 11 of debt stays on the books and the exploit's "debt not forgiven" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DebtToken debt = e.debt();
        LendingPool pool = e.pool();
        Cash cash = e.cash();

        vm.expectRevert(bytes("debt not forgiven"));
        e.run();

        // The run was rolled back: no debt minted, no cash moved, nothing forgiven.
        assertEq(debt.scaledBalance(BORROWER), 0, "no debt booked");
        assertEq(cash.balanceOf(address(e)), 0, "reserve unchanged");
        assertEq(e.debtAfter(), 0, "storage rolled back");

        // Replay the same steps without the final checks: the interest stays owed.
        pool.setNormalizedDebt(RAY);
        debt.mint(BORROWER, 110 ether, RAY);
        pool.setNormalizedDebt(RAY * 11 / 10);
        assertEq(debt.balanceOf(BORROWER), 121 ether, "owed before repay");
        (uint256 burned,, uint256 burnedScaled,) = debt.burn(BORROWER, 110 ether, RAY * 11 / 10);
        assertEq(burned, 110 ether, "repaid 110");
        assertEq(burnedScaled, 100 ether, "100 scaled units burned");
        assertEq(debt.scaledBalance(BORROWER), 10 ether, "10 scaled units left");
        assertEq(debt.balanceOf(BORROWER), 11 ether, "11 of interest still owed");
        assertEq(debt.totalSupply(), 10 ether, "scaled supply matches");
        console2.log("patched: debt left after repaying 110 of 121 (wei)");
        console2.log(debt.balanceOf(BORROWER));
    }

    /// Honest repayments still work: a partial repayment reduces the debt by exactly the
    /// amount paid, paying the remaining balanceOf clears the position, and an overpayment
    /// is capped at the debt.
    function test_patched_repaymentsSettleAtCurrentIndex() public {
        LendingPool pool = new LendingPool();
        DebtToken debt = new DebtToken(pool, address(this));
        address other = address(0xCAFE);
        uint256 index = RAY * 11 / 10;

        // Same index at mint and burn: burn is a plain 1:1 repayment.
        debt.mint(other, 50 ether, RAY);
        (uint256 paidSame,,,) = debt.burn(other, 20 ether, RAY);
        assertEq(paidSame, 20 ether, "repaid 20");
        assertEq(debt.balanceOf(other), 30 ether, "30 left at index 1.0");

        // Interest accrues: 110 borrowed at 1.0 is 121 at 1.1.
        debt.mint(BORROWER, 110 ether, RAY);
        pool.setNormalizedDebt(index);
        assertEq(debt.balanceOf(BORROWER), 121 ether, "121 owed");

        // Partial repayment of 55: 66 left.
        (uint256 paid1,,,) = debt.burn(BORROWER, 55 ether, index);
        assertEq(paid1, 55 ether, "repaid 55");
        assertEq(debt.balanceOf(BORROWER), 66 ether, "66 left");

        // Overpaying is capped at the 66 owed and clears the position.
        (uint256 paid2,,,) = debt.burn(BORROWER, 1000 ether, index);
        assertEq(paid2, 66 ether, "capped at the debt");
        assertEq(debt.balanceOf(BORROWER), 0, "position cleared");
        assertEq(debt.scaledBalance(BORROWER), 0, "no scaled dust");

        // The other borrower's position is untouched by the index move apart from interest.
        assertEq(debt.balanceOf(other), 33 ether, "30 at 1.0 is 33 at 1.1");
        assertEq(debt.totalSupply(), 30 ether, "only the other borrower's 30 scaled units remain");
    }
}
