// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MultiSourceLoan._baseLoanChecks
// reverts with "expired" when startTime + duration <= block.timestamp (was <), the fix Gondi
// shipped for Code4rena 2024-04 H-15. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi.sol";

// Patch verification for finding 35217 (_baseLoanChecks treats the exact expiry second as live).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35217-h-15-baseloanchecks-check-errors-for-expire-code4rena-gondi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35217PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address constant AUCTION = 0x671D353A77015fA0B747f24eb2a50b0E3340BD1d;

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
    }

    function _loan(uint256 duration) internal pure returns (MultiSourceLoan.Loan memory) {
        return MultiSourceLoan.Loan({
            id: Terms.LOAN_ID,
            borrower: Terms.BORROWER,
            startTime: Terms.START,
            duration: duration,
            tokenId: Terms.TOKEN_ID
        });
    }

    /// Same attack, same deployment, same second (timestamp 1 = startTime 0 + duration 1):
    /// addNewTranche now reverts with "expired", so loan id 1 can no longer be replaced
    /// while its auction is open, and the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        assertEq(block.timestamp, 1, "clock");
        Exploit e = _deploy();
        assertEq(address(e), EXPLOIT, "exploit");
        assertEq(address(e.auction()), AUCTION, "auction");
        MultiSourceLoan loan = e.loan();
        PrincipalToken token = e.token();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("expired"));
        e.run();

        // No bid is stranded in the auction, the loan was never mutated, no replacement id exists.
        assertEq(token.balanceOf(AUCTION), 0, "nothing locked in the auction");
        assertFalse(e.settleFailed(), "settle never failed");
        assertFalse(loan.mutated(), "loan not mutated");
        assertEq(loan.loanHash(Terms.LOAN_ID + 1), bytes32(0), "no replacement loan");
    }

    /// The liquidation the attack opens still works on the exact expiry second, the tranche
    /// is refused, loan id 1 keeps its hash and settlement pays the lender the full 1,000 WETH.
    function test_patched_liquidationAtExpirySettlesToLender() public {
        PrincipalToken token = new PrincipalToken();
        Auction auction = new Auction(token);
        MultiSourceLoan loan = new MultiSourceLoan(token, auction);
        MultiSourceLoan.Loan memory openLoan = _loan(Terms.DURATION);

        loan.seed(openLoan);
        token.mintAndApprove(address(this), address(loan), Terms.BID);
        loan.liquidate(openLoan);
        assertEq(token.balanceOf(address(auction)), Terms.BID, "bid in auction");

        vm.expectRevert(bytes("expired"));
        loan.addNewTranche(openLoan);
        assertEq(loan.loanHash(Terms.LOAN_ID), loan.hashLoan(openLoan), "loan id 1 still live");

        loan.settle(Terms.LOAN_ID);
        assertEq(token.balanceOf(address(auction)), 0, "auction emptied");
        assertEq(token.balanceOf(Terms.LENDER), Terms.BID, "lender paid 1,000 WETH");
        assertEq(loan.loanHash(Terms.LOAN_ID), bytes32(0), "settled loan cleared");
    }

    /// A loan that is still running (expiry one second in the future) cannot be liquidated
    /// and can still take a new tranche, exactly as before the fix.
    function test_patched_liveLoanStillTakesTranche() public {
        PrincipalToken token = new PrincipalToken();
        Auction auction = new Auction(token);
        MultiSourceLoan loan = new MultiSourceLoan(token, auction);
        MultiSourceLoan.Loan memory liveLoan = _loan(2); // expires at 2, now is 1

        loan.seed(liveLoan);
        token.mintAndApprove(address(this), address(loan), Terms.BID);
        vm.expectRevert(bytes("not due"));
        loan.liquidate(liveLoan);

        loan.addNewTranche(liveLoan);
        assertTrue(loan.mutated(), "tranche added");
        assertEq(loan.loanHash(Terms.LOAN_ID), bytes32(0), "old id replaced");
        MultiSourceLoan.Loan memory next = liveLoan;
        next.id = Terms.LOAN_ID + 1;
        assertEq(loan.loanHash(Terms.LOAN_ID + 1), loan.hashLoan(next), "new id stored");
    }
}
