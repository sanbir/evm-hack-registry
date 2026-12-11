// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mergeTranches() reverts with
// InvalidCallerError unless the caller is the lender of the merged tranches (the check
// Gondi shipped) and with MismatchError if the range spans another lender's tranche (the
// same-lender check production's _mergeTranches already has). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt.sol";

// Patch verification for finding 35212 (Gondi H-10, front-running repayLoan by rotating
// the loanId with mergeTranches). The control (the attack succeeds on the original code)
// is the PoC's own test,
// test/35212-h-10-the-attackers-front-running-repayloans-so-that-the-debt_exp.sol.
//
// Run offline: forge test --offline -vv
contract FrontrunRepayLoanPatchTest is Test {
    uint256 constant TOKEN_ID = 7;
    uint256 constant PRINCIPAL_A = 60e18;
    uint256 constant PRINCIPAL_B = 40e18;

    address constant BORROWER = address(0xB0B);
    address constant LENDER_A = address(0xA1);
    address constant LENDER_B = address(0xB2);
    address constant STRANGER = address(0xBAD);

    MockERC20 usdc;
    MockNFT nft;
    MultiSourceLoan msl;

    /// Same attack, patched contract: the Exploit's mergeTranches call is not made by the
    /// tranche lender, so it reverts and unwinds the whole run(). No loanId is rotated,
    /// no repay is blocked and the NFT never reaches lender A.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MultiSourceLoan lc = exp.loan();
        MockNFT n = exp.nft();
        MockERC20 token = exp.usdc();

        vm.expectRevert(MultiSourceLoan.InvalidCallerError.selector);
        exp.run();

        assertEq(n.ownerOf(exp.TOKEN_ID()), address(exp), "NFT stays with the borrower");
        assertTrue(n.ownerOf(exp.TOKEN_ID()) != exp.LENDER_A(), "lender A did not seize it");
        assertEq(lc.nextLoanId(), 1, "no loan id was written or rotated");
        assertEq(token.balanceOf(address(exp)), PRINCIPAL_A + PRINCIPAL_B, "borrower funds untouched");
        assertEq(exp.newLoanId(), 0, "no merged loan");
    }

    /// Step by step on a live 2-lender loan: a stranger's merge reverts with
    /// InvalidCallerError, lender A's attempt to fold lender B's tranche into its own
    /// reverts with MismatchError, so the loanId never changes and the borrower's repay
    /// with the original id goes through: both lenders are paid, the NFT comes back and
    /// nothing is left to liquidate.
    function test_patched_frontrunBlockedRepaySucceeds() public {
        _deploy();
        MultiSourceLoan.Loan memory L = _loan(LENDER_A, LENDER_B);
        vm.prank(BORROWER);
        uint256 loanId = msl.emitLoan(L);
        bytes32 h = msl.getLoanHash(loanId);

        vm.prank(STRANGER);
        vm.expectRevert(MultiSourceLoan.InvalidCallerError.selector);
        msl.mergeTranches(loanId, L, 0, 1);

        vm.prank(LENDER_A);
        vm.expectRevert(MultiSourceLoan.MismatchError.selector);
        msl.mergeTranches(loanId, L, 0, 1);

        assertEq(msl.getLoanHash(loanId), h, "loan id unchanged");
        assertEq(msl.nextLoanId(), 2, "no new loan id");

        vm.prank(BORROWER);
        msl.repayLoan(loanId, L);

        assertEq(nft.ownerOf(TOKEN_ID), BORROWER, "NFT returned to the borrower");
        assertEq(usdc.balanceOf(LENDER_A), PRINCIPAL_A, "lender A repaid");
        assertEq(usdc.balanceOf(LENDER_B), PRINCIPAL_B, "lender B repaid");
        assertEq(msl.getLoanHash(loanId), bytes32(0), "loan closed");

        vm.expectRevert(abi.encodeWithSelector(MultiSourceLoan.InvalidLoanError.selector, loanId));
        msl.liquidateLoan(loanId, L);
    }

    /// Merging still works for its legitimate user: a lender holding two tranches merges
    /// them into one (new loanId, one 100e18 tranche), and the borrower repays the merged
    /// loan under the new id.
    function test_patched_lenderMergesOwnTranches() public {
        _deploy();
        MultiSourceLoan.Loan memory L = _loan(LENDER_A, LENDER_A);
        vm.prank(BORROWER);
        uint256 loanId = msl.emitLoan(L);

        vm.prank(LENDER_A);
        (uint256 newId, MultiSourceLoan.Loan memory merged) = msl.mergeTranches(loanId, L, 0, 1);

        assertEq(newId, loanId + 1, "new loan id");
        assertEq(merged.tranche.length, 1, "single tranche");
        assertEq(merged.tranche[0].lender, LENDER_A, "lender kept");
        assertEq(merged.tranche[0].principalAmount, PRINCIPAL_A + PRINCIPAL_B, "principals summed");
        assertEq(msl.getLoanHash(loanId), bytes32(0), "old id retired");
        assertEq(msl.getLoanHash(newId), msl.loanHash(merged), "new id stored");

        vm.prank(BORROWER);
        msl.repayLoan(newId, merged);

        assertEq(nft.ownerOf(TOKEN_ID), BORROWER, "NFT returned");
        assertEq(usdc.balanceOf(LENDER_A), PRINCIPAL_A + PRINCIPAL_B, "lender repaid in full");
        assertEq(msl.getLoanHash(newId), bytes32(0), "merged loan closed");
    }

    function _deploy() internal {
        usdc = new MockERC20();
        nft = new MockNFT();
        msl = new MultiSourceLoan(usdc, nft);
        nft.mint(BORROWER, TOKEN_ID);
        usdc.mint(BORROWER, PRINCIPAL_A + PRINCIPAL_B);
        vm.startPrank(BORROWER);
        nft.setApprovalForAll(address(msl), true);
        usdc.approve(address(msl), type(uint256).max);
        vm.stopPrank();
    }

    function _loan(address lender0, address lender1) internal view returns (MultiSourceLoan.Loan memory L) {
        MultiSourceLoan.Tranche[] memory t = new MultiSourceLoan.Tranche[](2);
        t[0] = MultiSourceLoan.Tranche({
            lender: lender0,
            principalAmount: PRINCIPAL_A,
            aprBps: 1000,
            startTime: block.timestamp,
            accruedInterest: 0
        });
        t[1] = MultiSourceLoan.Tranche({
            lender: lender1,
            principalAmount: PRINCIPAL_B,
            aprBps: 1000,
            startTime: block.timestamp,
            accruedInterest: 0
        });
        L = MultiSourceLoan.Loan({
            borrower: BORROWER,
            nftCollateralAddress: address(nft),
            nftCollateralTokenId: TOKEN_ID,
            principalAddress: address(usdc),
            startTime: block.timestamp,
            duration: 30 days,
            tranche: t
        });
    }
}
