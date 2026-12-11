// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MultiSourceLoan.mergeTranches
// is nonReentrant, the fix Gondi shipped for C4 2024-04 H-14. Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code.sol";

/// An honest offer validator: it checks nothing and calls nothing back.
contract PassValidator is IOfferValidator {
    function validateOffer(uint256, Loan memory) external {}
}

// Patch verification for finding 35216 (mergeTranches lacks nonReentrant).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code_exp.sol.
//
// Run: cd 35216-h-14-mergetranchesrefinancepartial-lack-of-nonreentrant-code_exp && forge test --offline -vv
contract MergeTranchesPatchTest is Test {
    /// Same Exploit, same run(): the validator's reentrant mergeTranches now hits the lock
    /// refinance is holding, so the whole refinance, and with it the attack, reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Cash cash = exploit.cash();
        Nft nft = exploit.nft();
        MultiSourceLoan loan = exploit.loan();
        address victim = address(exploit.victim());
        assertEq(cash.balanceOf(victim), 1000 ether, "setup: victim funded");

        vm.expectRevert(MultiSourceLoan.Reentered.selector);
        exploit.run();

        // The victim keeps the 1,000 CASH, nothing was paid out and no loan was written.
        assertEq(cash.balanceOf(victim), 1000 ether, "victim kept the 1000 CASH");
        assertEq(cash.balanceOf(address(exploit)), 0, "attacker received nothing");
        assertEq(nft.ownerOf(1), address(exploit), "NFT never left the attacker: no loan was opened");
        assertEq(loan.nextId(), 1, "no loan id was used");
        assertEq(loan.loans(1), bytes32(0), "no loan stored");
        assertEq(loan.lock(), 0, "lock released");
    }

    /// mergeTranches still works for an honest caller outside any refinance: the loan moves
    /// to a new id, the old id is cleared, and the merged loan can be repaid.
    function test_patched_mergeTranchesStillWorks() public {
        (Cash cash, Nft nft, MultiSourceLoan loan) = _deploy();
        nft.mint(address(this), 7);
        nft.setApprovalForAll(address(loan), true);
        Loan memory l = Loan({borrower: address(this), lender: address(this), tokenId: 7, principal: 0});
        uint256 id1 = loan.seed(l);

        (uint256 mergedId, Loan memory merged) = loan.mergeTranches(id1, l, 0, 0);
        assertEq(mergedId, 2, "merged loan gets the next id");
        assertEq(loan.loans(id1), bytes32(0), "old loan cleared");
        assertEq(loan.loans(mergedId), LoanLib.hash(merged), "merged loan stored");
        assertEq(loan.lock(), 0, "lock released after merge");

        loan.repayLoan(mergedId, merged);
        assertEq(nft.ownerOf(7), address(this), "NFT returned on repay");
        assertEq(loan.loans(mergedId), bytes32(0), "merged loan cleared");
        assertEq(cash.balanceOf(address(this)), 0, "no cash moved");
    }

    /// Refinance with an honest validator still works, and a merge right after it (a separate
    /// call, lock free again) succeeds: one NFT, one live loan at every step.
    function test_patched_refinanceThenMergeStillWorks() public {
        (, Nft nft, MultiSourceLoan loan) = _deploy();
        PassValidator validator = new PassValidator();
        nft.mint(address(this), 9);
        nft.setApprovalForAll(address(loan), true);
        Loan memory l = Loan({borrower: address(this), lender: address(this), tokenId: 9, principal: 0});
        uint256 id1 = loan.seed(l);

        (uint256 refiId, Loan memory refi) = loan.refinanceFromLoanExecutionData(id1, l, address(validator));
        assertEq(refiId, 2, "refinance id");
        assertEq(loan.loans(id1), bytes32(0), "old loan cleared by refinance");
        assertEq(loan.loans(refiId), LoanLib.hash(refi), "refinanced loan stored");

        (uint256 mergedId, Loan memory merged) = loan.mergeTranches(refiId, refi, 0, 0);
        assertEq(mergedId, 3, "merge id");
        assertEq(loan.loans(refiId), bytes32(0), "refinanced loan cleared by merge");
        assertEq(loan.loans(mergedId), LoanLib.hash(merged), "merged loan stored");
        assertEq(nft.ownerOf(9), address(loan), "NFT escrowed once");
    }

    function _deploy() internal returns (Cash cash, Nft nft, MultiSourceLoan loan) {
        cash = new Cash();
        nft = new Nft();
        loan = new MultiSourceLoan(cash, nft);
    }
}
