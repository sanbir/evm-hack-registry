// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool._withdrawFromVault
// passes address(this) as the vault share owner, the account _depositIntoVault minted the
// shares to, as the audit recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57202-ownership-parameter-mismatch-in-lendingpools-vault-withdrawa.sol";

// Patch verification for finding 57202 (LendingPool withdraws vault shares with msg.sender as owner).
// The control (the withdraw reverts and the 100 crvUSD stays in the vault on the original
// code) is the PoC's own test,
// test/57202-ownership-parameter-mismatch-in-lendingpools-vault-withdrawa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57202PatchTest is Test {
    /// Same run, patched pool: the lender's withdraw no longer reverts, so the exploit's
    /// check that it did (require(withdrawReverted, "paid")) fails and the run is rolled back.
    /// The same deposit/withdraw by a lender now pays the 100 crvUSD out of the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        CurveVault vault = e.vault();
        LendingPool pool = e.pool();

        vm.expectRevert(bytes("paid"));
        e.run();

        // The run was rolled back: nothing is parked in the vault.
        assertEq(token.balanceOf(address(vault)), 0, "nothing stuck");
        assertEq(vault.sharesOf(address(pool)), 0, "no pool shares");

        // The same flow the exploit performs, as a lender: deposit 100, withdraw 100.
        address lender = makeAddr("lender");
        token.mint(lender, 100 ether);
        vm.startPrank(lender);
        token.approve(address(pool), 100 ether);
        pool.deposit(100 ether);
        assertEq(vault.sharesOf(address(pool)), 100 ether, "shares minted to the pool");
        assertEq(vault.allowance(lender, address(pool)), 0, "lender never approved the pool on the vault");
        pool.withdraw(100 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(lender), 100 ether, "lender paid");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.sharesOf(address(pool)), 0, "pool shares burned");
        assertEq(pool.supplied(lender), 0, "supplied cleared");
        assertEq(pool.totalVaultDeposits(), 0, "vault deposits cleared");
        console2.log("patched: lender withdrew (wei)");
        console2.log(token.balanceOf(lender));
    }

    /// Two lenders share the pool's vault position: partial withdrawals pay each lender
    /// only what they supplied, the accounting tracks the vault, and nobody can withdraw
    /// more than they supplied.
    function test_patched_lendersWithdrawTheirOwnSupply() public {
        Token token = new Token();
        CurveVault vault = new CurveVault(token);
        LendingPool pool = new LendingPool(token, vault);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, 100 ether);
        token.mint(bob, 50 ether);

        vm.startPrank(alice);
        token.approve(address(pool), 100 ether);
        pool.deposit(100 ether);
        vm.stopPrank();
        vm.startPrank(bob);
        token.approve(address(pool), 50 ether);
        pool.deposit(50 ether);
        vm.stopPrank();
        assertEq(vault.sharesOf(address(pool)), 150 ether, "pool holds all shares");
        assertEq(pool.totalVaultDeposits(), 150 ether, "vault deposits");

        vm.prank(alice);
        pool.withdraw(40 ether);
        assertEq(token.balanceOf(alice), 40 ether, "alice partial");
        assertEq(pool.supplied(alice), 60 ether, "alice remaining");
        assertEq(vault.sharesOf(address(pool)), 110 ether, "shares after alice");
        assertEq(pool.totalVaultDeposits(), 110 ether, "deposits after alice");

        // Bob cannot take more than his own 50 even though the pool's shares cover it.
        vm.prank(bob);
        vm.expectRevert(bytes("bal"));
        pool.withdraw(60 ether);

        vm.prank(bob);
        pool.withdraw(50 ether);
        assertEq(token.balanceOf(bob), 50 ether, "bob paid");
        vm.prank(alice);
        pool.withdraw(60 ether);
        assertEq(token.balanceOf(alice), 100 ether, "alice paid in full");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.sharesOf(address(pool)), 0, "shares burned");
        assertEq(pool.totalVaultDeposits(), 0, "deposits zero");
    }
}
