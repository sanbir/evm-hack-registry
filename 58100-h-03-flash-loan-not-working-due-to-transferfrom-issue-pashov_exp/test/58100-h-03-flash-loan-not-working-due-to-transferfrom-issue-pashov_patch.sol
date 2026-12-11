// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FlashLender.flashLoanSimple
// sends the loan with safeTransfer instead of safeTransferFrom(address(this), ...) and
// checks that the vault's balance rose by at least the fee, the fix Astrolab shipped in
// the Pashov fixes-review commit f34c311. Exploit.run() additionally gives the borrower
// the 1% fee, as it already does for the control borrower; every other line is unchanged.
import "../patch/src/test/58100-h-03-flash-loan-not-working-due-to-transferfrom-issue-pashov.sol";

/// A borrower that returns only the principal and keeps the fee.
contract PrincipalOnlyReceiver is IFlashLoanReceiver {
    Asset public asset;

    constructor(Asset _asset) {
        asset = _asset;
    }

    function executeOperation(address, uint256 amount, uint256, address, bytes calldata) external returns (bool) {
        asset.transfer(msg.sender, amount);
        return true;
    }
}

/// A borrower that keeps everything.
contract RunawayReceiver is IFlashLoanReceiver {
    function executeOperation(address, uint256, uint256, address, bytes calldata) external pure returns (bool) {
        return true;
    }
}

// Patch verification for finding 58100 (Astrolab H-03, flash loan pulls its own USDC with transferFrom).
// The control (the borrow reverts on the original code) is the PoC's own test,
// test/58100-h-03-flash-loan-not-working-due-to-transferfrom-issue-pashov_exp.sol.
//
// Run offline: cd 58100-h-03-flash-loan-not-working-due-to-transferfrom-issue-pashov_exp && forge test --offline -vv
contract Finding58100PatchTest is Test {
    uint256 constant LOAN = 250_000e6;
    uint256 constant FEE = 2_500e6;

    /// Same run, patched vault: the 250,000 USDC borrow now succeeds, so run()'s own
    /// check that the borrow reverted fails and the whole run is rolled back. The same
    /// borrow, made step by step on the patched vault, moves the principal and is repaid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("borrow did not revert"));
        e.run();

        // The steps of run() up to the borrow, on a fresh copy of the same contracts.
        Exploit fresh = new Exploit();
        Asset asset = fresh.asset();
        FlashLender lender = fresh.lender();
        HonestReceiver receiver = fresh.receiver();
        asset.mint(address(lender), LOAN);
        asset.mint(address(receiver), FEE);
        assertEq(asset.allowance(address(lender), address(lender)), 0, "the vault still never approved itself");

        lender.flashLoanSimple(receiver, LOAN, "");

        assertEq(receiver.received(), LOAN, "borrower received the 250,000 USDC");
        assertEq(receiver.repaid(), LOAN + FEE, "borrower repaid 252,500 USDC");
        assertEq(asset.balanceOf(address(lender)), LOAN + FEE, "vault earned the 2,500 USDC fee");
        assertEq(asset.balanceOf(address(receiver)), 0, "borrower kept nothing");
        assertEq(lender.totalLent(), LOAN, "the loan is booked");
    }

    /// The patched vault still enforces repayment and its limits.
    function test_patched_defaultsAndLimitsStillRevert() public {
        Asset asset = new Asset();
        FlashLender lender = new FlashLender(asset);
        asset.mint(address(lender), LOAN);

        // Principal back, fee kept: FlashLoanDefault.
        PrincipalOnlyReceiver cheap = new PrincipalOnlyReceiver(asset);
        vm.expectRevert(abi.encodeWithSelector(FlashLender.FlashLoanDefault.selector, address(this), LOAN));
        lender.flashLoanSimple(cheap, LOAN, "");

        // Nothing back: the balance delta underflows and the call reverts.
        RunawayReceiver runaway = new RunawayReceiver();
        vm.expectRevert(stdError.arithmeticError);
        lender.flashLoanSimple(runaway, LOAN, "");

        // More than the vault holds: AmountTooHigh.
        HonestReceiver honest = new HonestReceiver(asset);
        asset.mint(address(honest), FEE);
        vm.expectRevert(abi.encodeWithSelector(FlashLender.AmountTooHigh.selector, LOAN + 1));
        lender.flashLoanSimple(honest, LOAN + 1, "");

        assertEq(asset.balanceOf(address(lender)), LOAN, "vault lost nothing");
        assertEq(lender.totalLent(), 0, "no failed loan was booked");
    }

    /// Two honest loans in a row each pay the 1% fee.
    function test_patched_repeatedLoansPayFee() public {
        Asset asset = new Asset();
        FlashLender lender = new FlashLender(asset);
        HonestReceiver receiver = new HonestReceiver(asset);
        asset.mint(address(lender), LOAN);
        asset.mint(address(receiver), 1_000e6 + 1_500e6);

        lender.flashLoanSimple(receiver, 100_000e6, ""); // fee 1,000
        lender.flashLoanSimple(receiver, 150_000e6, ""); // fee 1,500

        assertEq(asset.balanceOf(address(lender)), LOAN + 2_500e6, "vault earned both fees");
        assertEq(asset.balanceOf(address(receiver)), 0, "borrower spent exactly the fees");
        assertEq(receiver.repaid(), 151_500e6, "last repayment is principal plus fee");
        assertEq(lender.totalLent(), 250_000e6, "both loans booked");
    }
}
