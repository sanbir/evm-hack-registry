// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _validateOfferExecution takes
// the execution duration and reverts with "invalid duration" when offer.duration is zero or
// the execution duration is longer than it, the check Gondi shipped for C4 2024-04 H-13 (PR #382).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import {
    Exploit,
    MultiSourceLoan,
    PrincipalToken,
    Terms
} from "../patch/src/test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution.sol";

// Patch verification for finding 35215 (execution duration not bounded by the signed offer).
// The control (the 365-day offer is filled for 730 days on the original code) is the PoC's
// own test, test/35215-h-13-processoffersfromexecutiondata-lack-of-check-execution_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35215PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 constant LENDER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address constant LENDER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address constant TOKEN = 0x8ea53755A6CB335DD77e8DfBE91078CF210015C7;
    address constant LOAN = 0x671D353A77015fA0B747f24eb2a50b0E3340BD1d;
    address constant BORROWER = 0x2222222222222222222222222222222222222222;

    function _deploy() internal returns (Exploit e) {
        vm.chainId(1);
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
        assertEq(address(e), EXPLOIT, "exploit");
        assertEq(address(e.token()), TOKEN, "token");
        assertEq(address(e.loan()), LOAN, "loan");
    }

    /// Same attack, patched loan: the 730-day fill of the 365-day offer reverts in
    /// _validateOfferExecution, before any interest is booked or WETH moves.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        MultiSourceLoan loan = e.loan();
        PrincipalToken token = e.token();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("invalid duration"));
        e.run();

        // The run was rolled back: no loan stored, nothing escrowed.
        assertEq(loan.storedDuration(), 0, "no stored duration");
        assertEq(loan.extraInterest(), 0, "no extra interest");
        assertEq(loan.bookedMaxInterest(), 0, "nothing booked");
        assertEq(loan.borrower(), address(0), "no borrower");
        assertEq(token.balanceOf(address(loan)), 0, "nothing escrowed");

        // Same offer and signature with the lender's 1,000 WETH actually posted: the
        // 730-day fill still reverts and the lender keeps every wei.
        token.mintAndApprove(LENDER, address(loan), Terms.PRINCIPAL);
        MultiSourceLoan.LoanOffer memory offer = loan.previewOffer();
        bytes memory sig = e.lenderSignature();
        vm.prank(address(e));
        vm.expectRevert(bytes("invalid duration"));
        loan.emitLoan(offer, Terms.EXECUTED, sig);
        assertEq(token.balanceOf(LENDER), Terms.PRINCIPAL, "lender keeps 1000 WETH");
        assertEq(token.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(loan.storedDuration(), 0, "still no loan");

        // One second past the signed term is already rejected.
        vm.prank(address(e));
        vm.expectRevert(bytes("invalid duration"));
        loan.emitLoan(offer, Terms.SIGNED + 1, sig);
    }

    /// An honest fill at exactly the signed 365 days still works: the borrower gets the
    /// principal and the loan books 100 WETH of interest, no extra.
    function test_patched_fillAtSignedDurationWorks() public {
        vm.chainId(1);
        PrincipalToken token = new PrincipalToken();
        MultiSourceLoan loan = new MultiSourceLoan(token);
        MultiSourceLoan.LoanOffer memory offer = loan.previewOffer();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(LENDER_PK, loan.digest(offer));
        bytes memory sig = abi.encodePacked(r, s, v);

        token.mintAndApprove(LENDER, address(loan), Terms.PRINCIPAL);
        vm.prank(BORROWER);
        token.approve(address(loan), type(uint256).max);

        vm.prank(BORROWER);
        loan.emitLoan(offer, Terms.SIGNED, sig);

        assertEq(loan.storedDuration(), Terms.SIGNED, "stored = signed");
        assertEq(loan.signedDuration(), Terms.SIGNED, "signed");
        assertEq(loan.extraInterest(), 0, "no extra interest");
        assertEq(loan.bookedMaxInterest(), Terms.PRINCIPAL + Terms.SIGNED_INTEREST, "1000 + 100 WETH");
        assertEq(loan.borrower(), BORROWER, "borrower");
        assertEq(token.balanceOf(BORROWER), Terms.PRINCIPAL, "borrower got 1000 WETH");
        assertEq(token.balanceOf(LENDER), 0, "lender lent 1000 WETH");
        assertEq(token.balanceOf(address(loan)), 0, "nothing escrowed");

        // A zero-duration offer is still rejected, as before the fix.
        offer.duration = 0;
        (v, r, s) = vm.sign(LENDER_PK, loan.digest(offer));
        vm.prank(BORROWER);
        vm.expectRevert(bytes("invalid duration"));
        loan.emitLoan(offer, 0, abi.encodePacked(r, s, v));
    }
}
