// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Deposits records shares of
// the vault's token balance in userSupply/totalSupply and withdraw burns the shares an
// amount is worth at the current balance (MixBytes' recommendation 1). Everything else,
// including the Exploit and the run it performs, is the vulnerable file unchanged.
import {Exploit, Deposits, RebaseToken} from
    "../patch/src/test/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt.sol";

// Patch verification for finding 49876 (rebase rewards stuck above userSupply).
// The control (25 stays in the vault on the original code) is the PoC's own test,
// test/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt_exp.sol.
//
// Run: cd 49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt_exp && forge test --offline -vv
contract Finding49876PatchTest is Test {
    /// Same run against the patched vault. The 100 withdrawal burns only 80 of the
    /// depositor's 100 shares, so the depositor still owns the 25 left in the vault and
    /// the run's final check (userSupply == 0, nothing left to claim) reverts.
    /// Then the same steps by a plain depositor: the 25 rebase units are withdrawable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RebaseToken token = e.token();
        Deposits vault = e.vault();

        vm.expectRevert(bytes("supply cleared"));
        e.run();
        // Rolled back: nothing deposited, nothing stuck.
        assertEq(token.balanceOf(address(vault)), 0, "vault empty after revert");
        assertEq(token.balanceOf(address(e)), 100, "depositor keeps 100");

        // The same steps, by this test contract as the depositor.
        RebaseToken t = new RebaseToken();
        Deposits v = new Deposits(t);
        t.mint(address(this), 100);
        v.deposit(address(t), 100);
        assertEq(v.userSupply(address(t), address(this)), 100, "100 shares");
        t.rebase(address(v), 25);
        assertEq(t.balanceOf(address(v)), 125, "cash is 125");

        assertEq(v.withdraw(address(t), 100), 100, "withdraw 100");
        assertEq(v.userSupply(address(t), address(this)), 20, "20 shares left, worth 25");
        assertEq(t.balanceOf(address(v)), 25, "25 in the vault");

        // The rebase is not stuck: the remaining 25 belongs to the depositor and comes out.
        assertEq(v.withdraw(address(t), 25), 25, "withdraw the rebase");
        assertEq(v.userSupply(address(t), address(this)), 0, "shares cleared");
        assertEq(v.totalSupply(address(t)), 0, "total cleared");
        assertEq(t.balanceOf(address(v)), 0, "nothing stuck");
        assertEq(t.balanceOf(address(this)), 125, "depositor got principal plus rebase");
        console2.log("patched: withdrew", t.balanceOf(address(this)));
        console2.log("patched: left in vault", t.balanceOf(address(v)));
    }

    /// Two depositors around a rebase: the rebase goes to the holder at the time, a later
    /// depositor buys in at the new price, and both get exactly their entitlement.
    /// withdraw cannot take more than the shares cover.
    function test_patched_rebaseSharedProRata() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        RebaseToken t = new RebaseToken();
        Deposits v = new Deposits(t);
        t.mint(alice, 100);
        t.mint(bob, 50);

        vm.prank(alice);
        v.deposit(address(t), 100);
        t.rebase(address(v), 25); // 125 cash, 100 shares: 1 share = 1.25
        vm.prank(bob);
        v.deposit(address(t), 50); // 50 * 100 / 125 = 40 shares
        assertEq(v.userSupply(address(t), bob), 40, "bob buys in at the new price");
        assertEq(v.totalSupply(address(t)), 140, "total shares");

        vm.prank(bob);
        vm.expectRevert(bytes("supply"));
        v.withdraw(address(t), 51); // more than bob's 50

        vm.prank(alice);
        assertEq(v.withdraw(address(t), 125), 125, "alice: principal plus the whole rebase");
        vm.prank(bob);
        assertEq(v.withdraw(address(t), 50), 50, "bob: his 50");

        assertEq(t.balanceOf(alice), 125, "alice balance");
        assertEq(t.balanceOf(bob), 50, "bob balance");
        assertEq(t.balanceOf(address(v)), 0, "vault empty");
        assertEq(v.totalSupply(address(t)), 0, "no shares left");
    }

    /// Without a rebase the vault behaves as before: shares equal amounts, partial and
    /// full withdrawals return what was deposited, and withdrawShares still works.
    function test_patched_plainDepositWithdraw() public {
        RebaseToken t = new RebaseToken();
        Deposits v = new Deposits(t);
        t.mint(address(this), 100);

        v.deposit(address(t), 100);
        assertEq(v.userSupply(address(t), address(this)), 100, "1:1 shares");
        assertEq(v.withdraw(address(t), 40), 40, "partial");
        assertEq(v.userSupply(address(t), address(this)), 60, "60 left");
        assertEq(v.withdrawShares(address(t)), 60, "rest via withdrawShares");
        assertEq(t.balanceOf(address(this)), 100, "all back");
        assertEq(t.balanceOf(address(v)), 0, "vault empty");
    }
}
