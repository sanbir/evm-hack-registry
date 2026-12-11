// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {
    Exploit,
    MultiSourceLoan,
    PrincipalToken,
    Terms
} from "../patch/src/test/35219-h-17-refinancefulladdnewtranche-reusing-a-lenders-signature.sol";

/// Patched MultiSourceLoan: addNewTranche verifies an AddNewTranche(RenegotiationOffer offer) EIP-712 digest,
/// refinanceFull keeps the plain RenegotiationOffer digest. The control is the PoC's own
/// test_exploit_second_tranche_pulls_signed_principal (original code).
contract Finding35219PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 constant LENDER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address constant LENDER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address constant LOAN = 0x671D353A77015fA0B747f24eb2a50b0E3340BD1d;

    bytes32 constant ADD_NEW_TRANCHE_TYPEHASH = keccak256(
        "AddNewTranche(RenegotiationOffer offer)RenegotiationOffer(uint256 renegotiationId,uint256 loanId,address lender,uint256 fee,uint256[] trancheIndex,uint256 principalAmount,uint256 aprBps,uint256 expirationTime,uint256 duration)"
    );

    function _deploy() internal returns (Exploit e) {
        vm.chainId(1);
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
        assertEq(address(e), EXPLOIT, "exploit");
        assertEq(address(e.loan()), LOAN, "loan");
    }

    function _newTrancheDigest(MultiSourceLoan book, MultiSourceLoan.RenegotiationOffer memory offer)
        internal
        view
        returns (bytes32)
    {
        bytes32 structHash = keccak256(abi.encode(ADD_NEW_TRANCHE_TYPEHASH, book.hashOffer(offer)));
        return keccak256(abi.encodePacked(hex"1901", book.DOMAIN_SEPARATOR(), structHash));
    }

    /// Same Exploit, same embedded refinance signature, same run(): addNewTranche no longer accepts it.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        MultiSourceLoan book = e.loan();
        PrincipalToken token = e.token();

        vm.expectRevert(bytes("sig"));
        e.run();
        assertEq(token.balanceOf(address(e)), 0, "borrower was paid");
        assertEq(e.profit(), 0, "profit");
        assertEq(book.getTotalLoansIssued(), 0, "loan state changed");

        // Step by step, with the loan seeded and the lender funded, as inside run().
        MultiSourceLoan.Loan memory openLoan = e.existingLoan();
        book.seed(Terms.LOAN_ID, openLoan);
        token.mintAndApprove(LENDER, address(book), Terms.PRINCIPAL);
        MultiSourceLoan.RenegotiationOffer memory offer = book.previewOffer();
        bytes memory sig = e.lenderSignature();

        vm.prank(address(e));
        vm.expectRevert(bytes("sig"));
        book.addNewTranche(offer, openLoan, sig);

        assertEq(token.balanceOf(LENDER), 1000 ether, "lender was pulled");
        assertEq(token.allowance(LENDER, address(book)), 1000 ether, "allowance spent");
        assertEq(token.balanceOf(address(e)), 0, "borrower was paid the second tranche");
        assertEq(book.getTotalLoansIssued(), 1, "second tranche opened");
        assertEq(book.paidToBorrower(), 0, "paid");
    }

    /// The refinance the lender actually signed still settles with the same embedded signature.
    function test_patched_signedRefinanceStillWorks() public {
        Exploit e = _deploy();
        e.showSignedRefinance();

        PrincipalToken token = e.token();
        assertEq(token.balanceOf(address(e)), 0, "borrower was paid");
        assertEq(token.balanceOf(LENDER), 0, "lender kept the principal");
        assertEq(token.balanceOf(Terms.OLD_LENDER), 1000 ether, "senior lender not repaid");
        assertEq(e.loan().paidToBorrower(), 0, "paid");
        assertEq(e.loan().pulledFromLender(), 1000 ether, "pulled");
        assertEq(e.loan().getTotalLoansIssued(), 2, "refinanced loan id");
    }

    /// A lender who signs the AddNewTranche type can fund a new tranche; that signature cannot be
    /// spent on refinanceFull (the reverse direction the mitigation review flagged).
    function test_patched_addNewTrancheWithItsOwnSignature() public {
        Exploit e = _deploy();
        MultiSourceLoan book = e.loan();
        PrincipalToken token = e.token();
        MultiSourceLoan.Loan memory openLoan = e.existingLoan();
        book.seed(Terms.LOAN_ID, openLoan);
        token.mintAndApprove(LENDER, address(book), Terms.PRINCIPAL);
        MultiSourceLoan.RenegotiationOffer memory offer = book.previewOffer();

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(LENDER_PK, _newTrancheDigest(book, offer));
        bytes memory trancheSig = abi.encodePacked(r, s, v);

        vm.prank(address(e));
        vm.expectRevert(bytes("sig"));
        book.refinanceFull(offer, openLoan, trancheSig);
        assertEq(token.balanceOf(Terms.OLD_LENDER), 0, "refinance ran on a tranche signature");

        vm.prank(address(e));
        (uint256 newId, MultiSourceLoan.Loan memory out) = book.addNewTranche(offer, openLoan, trancheSig);
        assertEq(newId, 2, "loan id");
        assertEq(out.principalAmount, 2000 ether, "principal");
        assertEq(out.tranche.length, 2, "tranches");
        assertEq(out.tranche[1].lender, LENDER, "junior lender");
        assertEq(out.tranche[1].floor, 1000 ether, "junior floor");
        assertEq(token.balanceOf(address(e)), 1000 ether, "borrower draw");
        assertEq(token.balanceOf(LENDER), 0, "lender funded");
    }
}
