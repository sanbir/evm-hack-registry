// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultLogic.burn now
// calls _verifyBalance, which checks availableBalance (totalSupplies - totalBorrows)
// before decrementing totalSupplies, as CAP shipped in PR #96. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61528-inconsistent-balance-tracking-vault-dos.sol";

// Patch verification for finding 61528 (inconsistent vault balance tracking).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61528-inconsistent-balance-tracking-vault-dos_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61528PatchTest is Test {
    /// Same Exploit, patched vault: burn(15) is refused because availableBalance is 10,
    /// so totalSupplies never falls below totalBorrows and borrowing stays open.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VaultLogic vault = exploit.vault();

        vm.expectRevert(bytes("InsufficientReserves"));
        exploit.run();

        assertFalse(exploit.confirmed(), "harm invariant not reached");
        // run() rolled back: the vault is still at the constructor zeros.
        assertEq(vault.totalSupplies(), 0, "supplies rolled back");
        assertEq(vault.totalBorrows(), 0, "borrows rolled back");

        // Replay the same seed/donate/burn the exploit uses, and keep the state.
        vault.seed(100, 90);
        vault.donate(5);
        vm.expectRevert(bytes("InsufficientReserves"));
        vault.burn(15);

        assertEq(vault.totalSupplies(), 100, "totalSupplies unchanged");
        assertEq(vault.totalBorrows(), 90, "totalBorrows unchanged");
        assertEq(vault.physicalBalance(), 105, "donation still held");
        assertEq(vault.availableBalance(), 10, "available still 10");
        assertEq(vault.maxBorrowable(10), 10, "borrow path still open");
        assertTrue(vault.totalSupplies() >= vault.totalBorrows(), "invariant holds");
    }

    /// Honest burns of the unborrowed accounting balance still succeed, including
    /// after a donation, and a later maxBorrowable read still sees the remainder.
    function test_patched_honestBurnAndBorrowStillWork() public {
        VaultLogic vault = new VaultLogic();
        vault.seed(100, 90);
        vault.donate(5);

        vault.burn(10);
        assertEq(vault.totalSupplies(), 90, "burned the available 10");
        assertEq(vault.totalBorrows(), 90, "borrows unchanged");
        assertEq(vault.physicalBalance(), 95, "physical after burn");
        assertEq(vault.availableBalance(), 0, "nothing left unborrowed");
        assertEq(vault.maxBorrowable(10), 0, "fully utilized, not bricked");
        assertTrue(vault.totalSupplies() >= vault.totalBorrows(), "invariant holds");

        VaultLogic open = new VaultLogic();
        open.seed(100, 50);
        open.burn(20);
        assertEq(open.totalSupplies(), 80, "honest burn");
        assertEq(open.maxBorrowable(10), 10, "borrow capacity remains");
        assertEq(open.availableBalance(), 30, "80 - 50");
    }
}
