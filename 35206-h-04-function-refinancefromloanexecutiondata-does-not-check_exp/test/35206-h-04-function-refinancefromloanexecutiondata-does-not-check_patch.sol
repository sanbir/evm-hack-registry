// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): refinanceFromLoanExecutionData()
// reverts with InvalidCollateralIdError unless executionData.tokenId equals the escrowed
// loan.nftCollateralTokenId, the check Gondi shipped for H-04. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.sol";

// Patch verification for finding 35206 (Gondi H-04, refinance with a spoofed tokenId).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check_exp.sol.
//
// Run offline: forge test --offline -vv
contract RefinanceTokenIdPatchTest is Test {
    uint256 constant JUNK_ID = 999;
    uint256 constant BLUECHIP_ID = 1;
    uint256 constant PRINCIPAL = 100e18;

    address constant LENDER_1 = address(0xA11CE);
    address constant LENDER_2 = address(0xB10E);
    address constant BORROWER = address(0xB0B);

    MockERC20 usdc;
    MockNFT nft;
    MultiSourceLoan loanContract;

    /// Same attack, patched contract: the refinance with executionData.tokenId = 1 while
    /// NFT #999 is escrowed reverts, which unwinds the whole run().
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MultiSourceLoan lc = exp.loanContract();
        MockERC20 token = exp.usdc();
        MockNFT n = exp.nft();

        vm.expectRevert(bytes("InvalidCollateralIdError"));
        exp.run();

        // No loan was funded against the blue-chip validation: no loan exists at all,
        // the lender capital is untouched and the junk NFT never left the borrower.
        assertEq(lc.nextLoanId(), 1, "no loan created");
        (,,,,,, bool active2) = lc.loans(2);
        assertFalse(active2, "no refinanced loan");
        assertEq(token.balanceOf(address(exp)), 2 * PRINCIPAL, "lender capital untouched");
        assertEq(n.ownerOf(JUNK_ID), address(exp), "junk NFT not escrowed");
    }

    /// Step by step with separate lenders: after a real loan on junk #999, the borrower's
    /// refinance into a blue-chip-only offer with the spoofed id reverts. The blue-chip
    /// lender pays nothing and its offer stays unfilled; the old loan is unchanged.
    function test_patched_spoofedRefinanceLeavesBlueChipLenderUntouched() public {
        _deploy();
        uint256 loanId = _openJunkLoan();

        usdc.mint(LENDER_2, PRINCIPAL);
        vm.prank(LENDER_2);
        usdc.approve(address(loanContract), type(uint256).max);
        uint256 blueOffer = loanContract.postOffer(_offer(LENDER_2, BLUECHIP_ID, PRINCIPAL));

        vm.prank(BORROWER);
        vm.expectRevert(bytes("InvalidCollateralIdError"));
        loanContract.refinanceFromLoanExecutionData(
            loanId,
            MultiSourceLoan.LoanExecutionData({tokenId: BLUECHIP_ID, principalReceiver: BORROWER, duration: 30 days}),
            blueOffer
        );

        assertEq(usdc.balanceOf(LENDER_2), PRINCIPAL, "blue-chip lender paid nothing");
        (address offerLender,,, uint256 offerId,) = loanContract.offers(blueOffer);
        assertEq(offerLender, LENDER_2, "offer still open");
        assertEq(offerId, BLUECHIP_ID, "offer still requires blue-chip");
        (,,, uint256 escrowed,, address lender, bool active) = loanContract.loans(loanId);
        assertTrue(active, "old loan still active");
        assertEq(lender, LENDER_1, "old lender unchanged");
        assertEq(escrowed, JUNK_ID, "junk still the collateral");
        assertEq(loanContract.nextLoanId(), 2, "no new loan");
    }

    /// Honest refinance still works: a new offer for the escrowed id #999 funds the
    /// borrower, repays the old lender, and the new loan is secured by the same NFT.
    function test_patched_honestRefinanceStillWorks() public {
        _deploy();
        uint256 loanId = _openJunkLoan();

        uint256 newPrincipal = 150e18;
        usdc.mint(LENDER_2, newPrincipal);
        vm.prank(LENDER_2);
        usdc.approve(address(loanContract), type(uint256).max);
        uint256 newOffer = loanContract.postOffer(_offer(LENDER_2, JUNK_ID, newPrincipal));

        vm.startPrank(BORROWER);
        usdc.approve(address(loanContract), type(uint256).max);
        loanContract.refinanceFromLoanExecutionData(
            loanId,
            MultiSourceLoan.LoanExecutionData({tokenId: JUNK_ID, principalReceiver: BORROWER, duration: 30 days}),
            newOffer
        );
        vm.stopPrank();

        assertEq(usdc.balanceOf(LENDER_1), PRINCIPAL, "old lender repaid");
        assertEq(usdc.balanceOf(LENDER_2), 0, "new lender funded the loan");
        assertEq(usdc.balanceOf(BORROWER), newPrincipal, "borrower nets the new principal");

        (,,,,,, bool oldActive) = loanContract.loans(loanId);
        assertFalse(oldActive, "old loan closed");
        (address b,,, uint256 id, uint256 amt, address lender, bool active) = loanContract.loans(2);
        assertTrue(active, "new loan active");
        assertEq(b, BORROWER, "same borrower");
        assertEq(id, JUNK_ID, "secured by the escrowed NFT");
        assertEq(amt, newPrincipal, "new principal");
        assertEq(lender, LENDER_2, "new lender");
        assertEq(nft.ownerOf(JUNK_ID), address(loanContract), "NFT stays in escrow");
    }

    function _deploy() internal {
        usdc = new MockERC20();
        nft = new MockNFT();
        loanContract = new MultiSourceLoan(usdc, nft);
        nft.mint(BORROWER, JUNK_ID);
        nft.mint(address(0xDEAD), BLUECHIP_ID);
        vm.prank(BORROWER);
        nft.setApprovalForAll(address(loanContract), true);
    }

    function _openJunkLoan() internal returns (uint256 loanId) {
        usdc.mint(LENDER_1, PRINCIPAL);
        vm.prank(LENDER_1);
        usdc.approve(address(loanContract), type(uint256).max);
        uint256 junkOffer = loanContract.postOffer(_offer(LENDER_1, JUNK_ID, PRINCIPAL));
        vm.prank(BORROWER);
        loanId = loanContract.startLoan(junkOffer, JUNK_ID);
        assertEq(nft.ownerOf(JUNK_ID), address(loanContract), "junk escrowed");
        assertEq(usdc.balanceOf(BORROWER), PRINCIPAL, "borrower funded");
    }

    function _offer(address lender, uint256 tokenId, uint256 amount)
        internal
        view
        returns (MultiSourceLoan.LoanOffer memory)
    {
        return MultiSourceLoan.LoanOffer({
            lender: lender,
            principalAddress: address(usdc),
            nftCollateralAddress: address(nft),
            nftCollateralTokenId: tokenId,
            principalAmount: amount
        });
    }
}
