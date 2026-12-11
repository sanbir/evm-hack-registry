// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): InvoiceManager.cancelInvoice
// transfers every credited amount back to the invoice's stored smartWallet before it
// deletes the accounting, as Shieldify's recommendation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded.sol";

// Patch verification for finding 62849 (H-02: paid tokens by smart contract wallets
// are not refunded when cancelling an invoice). The control (the partial payment is
// locked on the original code) is the PoC's own test,
// test/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded_exp.sol.
//
// Run offline: forge test --offline -vv
contract PaidTokensRefundedPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant SESSION_KEY = 0x0000000000000000000000000000000000005151;
    address internal constant SOLVER = 0x0000000000000000000000000000000000050100;
    bytes32 internal constant BID_HASH = keccak256("bid-62849");

    uint256 internal constant EXPECTED_TOTAL = 100 ether;
    uint256 internal constant PARTIAL_PAID = 40 ether;

    /// Same run, patched InvoiceManager: cancelInvoice refunds the 40e18 the wallet paid
    /// in, so the exploit's check that the wallet stayed debited fails and the run reverts.
    /// The same steps replayed without the exploit's assertions show the refund itself.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("SCW must be debited its full partial payment"));
        e.run();

        // The run was rolled back: nothing was marked as locked.
        assertEq(e.strandedLocked(), 0, "no locked amount recorded");
        assertEq(e.sinkMarkerBalance(), 0, "no LOCKED-USDC marked to the sink");

        // The exploit's exact sequence (create, partial pay + credit, blocked settle,
        // SETTLER cancel) against the patched InvoiceManager, without its assertions.
        MiniToken token = new MiniToken("USD Coin", "USDC");
        SmartWallet wallet = new SmartWallet(address(this));
        InvoiceManager im = new InvoiceManager(address(this), address(this));
        token.mint(address(wallet), PARTIAL_PAID);

        im.createInvoice(SESSION_KEY, address(wallet), SOLVER, BID_HASH, address(token), EXPECTED_TOTAL);
        wallet.pay(address(token), address(im), PARTIAL_PAID);
        im.creditTokensToInvoice(SESSION_KEY, address(token), PARTIAL_PAID);
        assertEq(token.balanceOf(address(wallet)), 0, "wallet paid 40e18 in");
        assertEq(token.balanceOf(address(im)), PARTIAL_PAID, "InvoiceManager holds the partial payment");

        vm.expectRevert(
            abi.encodeWithSelector(
                InvoiceManager.IM_InvoiceNotFullyCredited.selector,
                SESSION_KEY,
                address(token),
                EXPECTED_TOTAL,
                PARTIAL_PAID
            )
        );
        im.settleInvoice(SESSION_KEY);

        im.cancelInvoice(SESSION_KEY, "session expired; partial payment");

        // Harm check: the wallet has its partial payment back, nothing is stranded.
        assertEq(token.balanceOf(address(wallet)), PARTIAL_PAID, "wallet refunded its 40e18");
        assertEq(token.balanceOf(address(im)), 0, "nothing left stranded in InvoiceManager");
        assertFalse(im.invoiceExists(SESSION_KEY), "invoice cleaned up");
        assertEq(token.balanceOf(SOLVER), 0, "solver paid nothing for an unsettled invoice");
        console2.log("wallet balance after cancel", token.balanceOf(address(wallet)));
        console2.log("InvoiceManager balance after cancel", token.balanceOf(address(im)));
    }

    /// Honest flows still work: a fully credited invoice settles to the solver, an
    /// uncredited invoice cancels without moving tokens, and a cancel refunds only that
    /// invoice's credits (other invoices' tokens held by the manager are untouched).
    function test_patched_settleAndCancelStillWork() public {
        MiniToken token = new MiniToken("USD Coin", "USDC");
        SmartWallet walletA = new SmartWallet(address(this));
        SmartWallet walletB = new SmartWallet(address(this));
        InvoiceManager im = new InvoiceManager(address(this), address(this));
        address sessionA = address(0xA11CE);
        address sessionB = address(0xB0B);
        address sessionC = address(0xC0C);

        // Invoice A: fully paid and credited -> settles to the solver.
        token.mint(address(walletA), EXPECTED_TOTAL);
        im.createInvoice(sessionA, address(walletA), SOLVER, keccak256("bid-A"), address(token), EXPECTED_TOTAL);
        walletA.pay(address(token), address(im), EXPECTED_TOTAL);
        im.creditTokensToInvoice(sessionA, address(token), EXPECTED_TOTAL);

        // Invoice B: partially paid (30e18 of 100e18) by another wallet.
        token.mint(address(walletB), 30 ether);
        im.createInvoice(sessionB, address(walletB), SOLVER, keccak256("bid-B"), address(token), EXPECTED_TOTAL);
        walletB.pay(address(token), address(im), 30 ether);
        im.creditTokensToInvoice(sessionB, address(token), 30 ether);

        // Invoice C: created, nothing paid.
        im.createInvoice(sessionC, address(walletB), SOLVER, keccak256("bid-C"), address(token), EXPECTED_TOTAL);

        assertEq(token.balanceOf(address(im)), EXPECTED_TOTAL + 30 ether, "manager holds A + B payments");

        // Cancel C: no credits, no transfer.
        im.cancelInvoice(sessionC, "never paid");
        assertFalse(im.invoiceExists(sessionC), "C cancelled");
        assertEq(token.balanceOf(address(im)), EXPECTED_TOTAL + 30 ether, "C cancel moved nothing");
        assertEq(token.balanceOf(address(walletB)), 0, "B wallet not paid from C");

        // Cancel B: refunds exactly B's 30e18 to B's wallet, A's funds stay.
        im.cancelInvoice(sessionB, "session expired");
        assertEq(token.balanceOf(address(walletB)), 30 ether, "B refunded its 30e18");
        assertEq(token.balanceOf(address(im)), EXPECTED_TOTAL, "A's 100e18 still held");

        // Settle A: the solver gets the full 100e18.
        im.settleInvoice(sessionA);
        assertEq(token.balanceOf(SOLVER), EXPECTED_TOTAL, "solver paid for A");
        assertEq(token.balanceOf(address(im)), 0, "manager empty");
        assertFalse(im.invoiceExists(sessionA), "A settled and cleaned up");

        // Cancelling an unknown invoice still reverts.
        vm.expectRevert(InvoiceManager.IM_InvoiceNotFound.selector);
        im.cancelInvoice(sessionA, "already settled");
    }
}
