// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DebtToken.burn compares the
// payment with the accrued interest before subtracting, as the Pashov recommendation
// intends. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa.sol";

// Patch verification for finding 66353 (DebtToken.burn underflows on a partial interest payment).
// The control (the 50 payment reverts and only the full 100 clears interest on the original
// code) is the PoC's own test,
// test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66353PatchTest is Test {
    /// Same run, patched DebtToken: the 50 payment is accepted and lowers interest to 50.
    /// The script's follow-up 100 payment then exceeds the 50 left of its approval, so the
    /// run reverts and is rolled back. The borrower is never made to pay the full 100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DebtToken debt = e.debt();
        Token asset = e.asset();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Rolled back: nothing was taken from the borrower.
        assertEq(asset.balanceOf(address(debt)), 0, "debt token holds nothing");
        assertEq(asset.balanceOf(address(e)), 100 ether, "borrower keeps its 100");
        assertEq(debt.scaledBalanceIncrease(), 100 ether, "interest untouched by the rolled-back run");

        // The step the exploit shows to be impossible now works: a borrower who pays 50
        // reduces the interest to 50 and is charged exactly 50.
        address borrower = makeAddr("borrower");
        asset.mint(borrower, 50 ether);
        vm.startPrank(borrower);
        asset.approve(address(debt), 50 ether);
        debt.burn(50 ether);
        vm.stopPrank();
        assertEq(debt.scaledBalanceIncrease(), 50 ether, "interest 100 -> 50");
        assertEq(debt.scaledBalance(), 1000 ether, "principal unchanged");
        assertEq(debt.burnedPrincipal(), 0, "no principal burned");
        assertEq(asset.balanceOf(address(debt)), 50 ether, "only 50 pulled");
        assertEq(asset.balanceOf(borrower), 0, "borrower paid 50, not 100");
        console2.log("patched: interest after a 50 payment", debt.scaledBalanceIncrease());
    }

    /// The patched burn still handles every repayment size: partial interest, exact
    /// interest, principal after interest, and one payment covering interest plus principal.
    function test_patched_partialExactAndPrincipalRepayment() public {
        Token asset = new Token("debt");
        DebtToken debt = new DebtToken(asset);
        asset.mint(address(this), 1000 ether);
        asset.approve(address(debt), type(uint256).max);

        debt.burn(50 ether); // below the interest
        assertEq(debt.scaledBalanceIncrease(), 50 ether, "partial: interest 100 -> 50");
        assertEq(debt.scaledBalance(), 1000 ether, "partial: principal unchanged");

        debt.burn(50 ether); // exactly the remaining interest
        assertEq(debt.scaledBalanceIncrease(), 0, "exact: interest cleared");
        assertEq(debt.scaledBalance(), 1000 ether, "exact: principal unchanged");
        assertEq(debt.burnedPrincipal(), 0, "exact: no principal burned");

        debt.burn(30 ether); // no interest left: all principal
        assertEq(debt.scaledBalance(), 970 ether, "principal 1000 -> 970");
        assertEq(debt.burnedPrincipal(), 30 ether, "30 principal burned");
        assertEq(asset.balanceOf(address(debt)), 130 ether, "130 paid in total");

        // One payment larger than the interest: interest first, the excess burns principal.
        DebtToken debt2 = new DebtToken(asset);
        asset.approve(address(debt2), type(uint256).max);
        debt2.burn(150 ether);
        assertEq(debt2.scaledBalanceIncrease(), 0, "overpay: interest cleared");
        assertEq(debt2.scaledBalance(), 950 ether, "overpay: 50 principal burned");
        assertEq(debt2.burnedPrincipal(), 50 ether, "overpay: burnedPrincipal 50");
    }
}
