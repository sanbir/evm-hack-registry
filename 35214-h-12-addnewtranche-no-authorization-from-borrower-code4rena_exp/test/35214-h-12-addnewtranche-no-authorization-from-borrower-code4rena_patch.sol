// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): addNewTranche first requires
// msg.sender == loan.borrower, the caller check Gondi shipped for C4 2024-04 H-12.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/35214-h-12-addnewtranche-no-authorization-from-borrower-code4rena.sol";

// Patch verification for finding 35214 (addNewTranche has no authorization from the borrower).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35214-h-12-addnewtranche-no-authorization-from-borrower-code4rena_exp.sol.
//
// Run offline: forge test --offline -vv
contract AddNewTranchePatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 constant LENDER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    /// Same attack, patched loan: the non-borrower caller is rejected before the lender is
    /// pulled, so the borrower's debt, the lender's WETH and the protocol balance are untouched.
    function test_patched_exploitBlocked() public {
        vm.chainId(1);
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        Exploit e = new Exploit();
        PrincipalToken token = e.token();
        MultiSourceLoan loan = e.loan();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("caller"));
        e.run();

        assertEq(token.balanceOf(Terms.LENDER), 0, "lender never funded: run rolled back");
        assertEq(token.balanceOf(Terms.PROTOCOL), 0, "no fee pulled to the protocol");
        assertEq(token.balanceOf(Terms.BORROWER), 0, "borrower balance unchanged");
        assertEq(loan.pulledFromLender(), 0, "nothing pulled");
        assertEq(loan.paidToBorrower(), 0, "nothing paid");
        assertEq(loan.escrowedTokenId(), 0, "loan not even seeded: whole run reverted");
    }

    /// Same signed offer and loan, state seeded first: a non-borrower caller (here the
    /// signing lender itself) is rejected and nothing moves; the loan keeps its 1,000 WETH debt.
    function test_patched_nonBorrowerCallerRejected() public {
        (PrincipalToken token, MultiSourceLoan loan, MultiSourceLoan.Loan memory open) = _seeded();
        MultiSourceLoan.RenegotiationOffer memory offer = loan.previewOffer();
        bytes memory sig = _sign(loan, offer);
        token.mintAndApprove(Terms.LENDER, address(loan), Terms.PRINCIPAL);

        vm.prank(Terms.LENDER);
        vm.expectRevert(bytes("caller"));
        loan.addNewTranche(offer, open, sig);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("caller"));
        loan.addNewTranche(offer, open, sig);

        assertEq(token.balanceOf(Terms.LENDER), Terms.PRINCIPAL, "lender keeps 1,000 WETH");
        assertEq(token.balanceOf(Terms.PROTOCOL), 0, "no fee");
        assertEq(loan.pulledFromLender(), 0, "nothing pulled");
    }

    /// The borrower can still add a tranche: a fair offer (1,000 WETH principal, 10 WETH fee,
    /// 1,000 bps) signed by the lender, submitted by the borrower, pays the borrower 990 WETH,
    /// sends the 10 WETH fee to the protocol and records the new 2,000 WETH loan under id 2.
    function test_patched_borrowerCanAddTranche() public {
        (PrincipalToken token, MultiSourceLoan loan, MultiSourceLoan.Loan memory open) = _seeded();
        MultiSourceLoan.RenegotiationOffer memory offer = loan.previewOffer();
        offer.fee = 10 ether;
        offer.aprBps = 1_000;
        bytes memory sig = _sign(loan, offer);
        token.mintAndApprove(Terms.LENDER, address(loan), Terms.PRINCIPAL);

        vm.prank(Terms.BORROWER);
        (uint256 newId, MultiSourceLoan.Loan memory out) = loan.addNewTranche(offer, open, sig);

        assertEq(newId, 2, "new loan id");
        assertEq(out.borrower, Terms.BORROWER, "borrower");
        assertEq(out.principalAmount, 2 * Terms.PRINCIPAL, "debt after the borrower's own tranche");
        assertEq(out.tranche.length, 2, "tranche appended");
        assertEq(out.tranche[1].lender, Terms.LENDER, "junior lender");
        assertEq(out.tranche[1].floor, Terms.PRINCIPAL, "junior floor");
        assertEq(out.tranche[1].aprBps, 1_000, "apr");
        assertEq(token.balanceOf(Terms.BORROWER), 990 ether, "borrower paid principal - fee");
        assertEq(token.balanceOf(Terms.PROTOCOL), 10 ether, "fee to protocol");
        assertEq(token.balanceOf(Terms.LENDER), 0, "lender funded the tranche");
        assertEq(loan.paidToBorrower(), 990 ether, "paidToBorrower");
        assertEq(loan.pulledFromLender(), 10 ether, "fee cut");

        // The old loan id is retired and the new one is live: the same offer cannot be replayed on id 1.
        vm.prank(Terms.BORROWER);
        vm.expectRevert(bytes("loan"));
        loan.addNewTranche(offer, open, sig);
    }

    function _seeded() internal returns (PrincipalToken token, MultiSourceLoan loan, MultiSourceLoan.Loan memory open) {
        token = new PrincipalToken();
        loan = new MultiSourceLoan(token);
        MultiSourceLoan.Tranche[] memory tranches = new MultiSourceLoan.Tranche[](1);
        tranches[0] = MultiSourceLoan.Tranche({
            loanId: Terms.LOAN_ID,
            floor: 0,
            principalAmount: Terms.PRINCIPAL,
            lender: Terms.OLD_LENDER,
            accruedInterest: 0,
            startTime: block.timestamp,
            aprBps: 1_000
        });
        open = MultiSourceLoan.Loan({
            borrower: Terms.BORROWER,
            nftCollateralTokenId: Terms.TOKEN_ID,
            nftCollateralAddress: Terms.COLLECTION,
            principalAddress: address(token),
            principalAmount: Terms.PRINCIPAL,
            startTime: block.timestamp,
            duration: Terms.DURATION,
            tranche: tranches
        });
        loan.seed(Terms.LOAN_ID, open);
        assertEq(loan.escrowedTokenId(), Terms.TOKEN_ID, "setup: NFT 42 escrowed");
    }

    function _sign(MultiSourceLoan loan, MultiSourceLoan.RenegotiationOffer memory offer)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(LENDER_PK, loan.digest(offer));
        return abi.encodePacked(r, s, v);
    }
}
