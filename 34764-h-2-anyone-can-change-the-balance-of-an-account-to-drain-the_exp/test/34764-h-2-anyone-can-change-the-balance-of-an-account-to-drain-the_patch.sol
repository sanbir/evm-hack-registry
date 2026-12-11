// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AccountBook's
// batchUpdateAccountToken no longer writes a balance; it reverts "removed" for every
// caller. Balances change only through deposit (tokens pulled first) and withdraw.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs, and the guarded AccountBookFixed control.
import "../patch/src/test/34764-h-2-anyone-can-change-the-balance-of-an-account-to-drain-the.sol";

// Patch verification for finding 34764 (Elfi batchUpdateAccountToken, Sherlock H-2).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/34764-h-2-anyone-can-change-the-balance-of-an-account-to-drain-the_exp.sol.
//
// Run offline: cd 34764-h-2-anyone-can-change-the-balance-of-an-account-to-drain-the_exp && forge test --offline -vv
contract Finding34764PatchTest is Test {
    address constant HONEST = address(0x5555);
    address constant VICTIM = 0x3333333333333333333333333333333333333333;

    /// Same Exploit, patched book: the credit reverts "removed", the whole run() is
    /// rolled back, and the victim's deposit never leaves the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 token = e.token();
        PortfolioVault vault = e.vault();
        AccountBook book = e.book();

        vm.expectRevert(bytes("removed"));
        e.run();

        // Nothing was credited or withdrawn.
        assertEq(token.balanceOf(address(e)), 0, "attacker holds no USDC");
        assertEq(book.balanceOf(address(e)), 0, "attacker book balance not written");
        assertEq(e.taken(), 0, "nothing taken");

        // Replay the same steps with the credit caught: the deposits stand, the credit
        // is rejected, and the attacker can withdraw only its own 1 USDC seed.
        uint256 victimDeposit = e.VICTIM_DEPOSIT();
        uint256 seed = e.SEED();
        uint256 stolen = e.STOLEN();
        vm.startPrank(address(e)); // the Erc20 owner, so it can mint like run() does
        token.mint(address(e), victimDeposit + seed);
        book.deposit(VICTIM, victimDeposit);
        book.deposit(address(e), seed);
        vm.expectRevert(bytes("removed"));
        book.batchUpdateAccountToken(address(e), int256(stolen));
        assertEq(book.balanceOf(address(e)), seed, "attacker balance is only its seed");
        vm.expectRevert(bytes("balance"));
        book.withdraw(stolen, address(e));
        book.withdraw(seed, address(e));
        vm.stopPrank();

        assertEq(token.balanceOf(address(vault)), victimDeposit, "vault keeps the victim's 1,000,000 USDC");
        assertEq(book.balanceOf(VICTIM), victimDeposit, "victim still booked for 1,000,000");
        assertEq(token.balanceOf(address(e)), seed, "attacker gets back only its 1 USDC");

        emit log_named_decimal_uint("patched: vault USDC after attack", token.balanceOf(address(vault)), 6);
        emit log_named_decimal_uint("patched: attacker USDC after attack", token.balanceOf(address(e)), 6);
    }

    /// The book still serves honest users: deposits are credited exactly once, a user
    /// withdraws their own funds, and nobody can push a balance up or down directly.
    function test_patched_depositAndWithdrawStillWork() public {
        Erc20 token = new Erc20();
        PortfolioVault vault = new PortfolioVault();
        AccountBook book = new AccountBook(token, vault);
        vault.setBook(address(book));

        token.mint(address(this), 1_000_000e6);
        book.deposit(VICTIM, 1_000_000e6);

        token.mint(HONEST, 250e6);
        vm.startPrank(HONEST);
        book.deposit(HONEST, 250e6);
        assertTrue(book.exists(HONEST), "account opened");
        assertEq(book.balanceOf(HONEST), 250e6, "deposit credited");
        assertEq(token.balanceOf(address(vault)), 1_000_250e6, "vault holds both deposits");

        book.withdraw(100e6, HONEST);
        assertEq(book.balanceOf(HONEST), 150e6, "balance after withdraw");
        assertEq(token.balanceOf(HONEST), 100e6, "user paid out");

        // Neither an increase nor a decrease can be written directly.
        vm.expectRevert(bytes("removed"));
        book.batchUpdateAccountToken(HONEST, int256(1));
        vm.expectRevert(bytes("removed"));
        book.batchUpdateAccountToken(VICTIM, -int256(1_000_000e6));
        vm.stopPrank();

        assertEq(book.balanceOf(VICTIM), 1_000_000e6, "victim balance untouched");
        assertEq(token.balanceOf(address(vault)), 1_000_150e6, "vault matches the book");
    }
}
