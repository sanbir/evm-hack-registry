// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Loan.calculateSchedule
// subtracts transferOutWindowDurationDays as the second term instead of subtracting
// transferInWindowDurationDays twice, the formula in OpenTrade's shipped Loan.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/47891-incorrect-timestamp-calculation-ottersec-none-opentrade-pdf.sol";

// Patch verification for finding 47891 (OpenTrade early-redeem closing timestamp).
// The control (the day-24 request is paid on the original code) is the PoC's own test,
// test/47891-incorrect-timestamp-calculation-ottersec-none-opentrade-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47891PatchTest is Test {
    address internal constant LENDER = 0x0000000000000000000000000000000000000B0b;
    uint256 internal constant START = 1_700_000_000;
    uint256 internal constant PRINCIPAL = 1000 ether;

    /// Same run, patched Loan: the early-redeem window closes on day 23, so the
    /// day-24 request reverts and no principal reaches the lender.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        Loan loan = e.loan();

        vm.expectRevert(bytes("early redeem closed"));
        e.run();

        // The run was rolled back: nothing unlocked, nothing paid.
        assertEq(token.balanceOf(LENDER), 0, "lender was paid");
        assertEq(token.balanceOf(address(loan)), 0, "mint rolled back");
        assertEq(loan.unlocked(), 0, "unlocked");
        assertEq(e.paid(), 0, "paid");

        // The schedule the run computes now closes on the fair day.
        loan.openSchedule();
        assertEq(loan.earlyRedeemRequestClosingTimestamp(), START + 23 days, "patched close");
        assertEq(loan.earlyRedeemRequestClosingTimestamp(), loan.fairClosing(), "close == fair close");
        console2.log("patched close (days after start)");
        console2.log((loan.earlyRedeemRequestClosingTimestamp() - START) / 1 days);
    }

    /// An honest early redeem still works: a request on or before day 23 is paid in
    /// full, a request on day 24 is rejected.
    function test_patched_earlyRedeemUntilCorrectedClose() public {
        MockToken token = new MockToken();
        Loan loan = new Loan(address(token), LENDER, START);
        token.mint(address(loan), PRINCIPAL);
        loan.openSchedule();
        assertEq(loan.earlyRedeemRequestClosingTimestamp(), START + 23 days, "corrected close");

        vm.expectRevert(bytes("early redeem closed"));
        loan.requestEarlyRedeem(START + 24 days);
        assertEq(token.balanceOf(LENDER), 0, "day-24 request unlocked funds");

        uint256 paid = loan.requestEarlyRedeem(START + 23 days);
        assertEq(paid, PRINCIPAL, "request on the corrected close was not paid");
        assertEq(loan.unlocked(), PRINCIPAL, "unlocked");
        assertEq(token.balanceOf(LENDER), PRINCIPAL, "lender was not paid at the close");
        assertEq(token.balanceOf(address(loan)), 0, "loan emptied");
    }

    /// The corrected close tracks the settings: it is the patched Loan's own
    /// fairClosing() and matches LoanFixed from the PoC's control test.
    function test_patched_closeMatchesReferenceFormula() public {
        MockToken token = new MockToken();
        Loan loan = new Loan(address(token), LENDER, START);
        LoanFixed reference_ = new LoanFixed(address(token), LENDER, START);
        loan.openSchedule();
        reference_.openSchedule();
        assertEq(loan.earlyRedeemRequestClosingTimestamp(), reference_.earlyRedeemRequestClosingTimestamp(), "same as LoanFixed");
        assertEq(loan.earlyRedeemRequestClosingTimestamp(), loan.fairClosing(), "same as fairClosing");
    }
}
