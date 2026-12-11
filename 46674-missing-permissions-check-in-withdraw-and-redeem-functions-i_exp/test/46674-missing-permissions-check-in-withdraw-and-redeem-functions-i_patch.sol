// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC4626i.redeem and withdraw
// now require msg.sender to be the owner or to hold enough allowance, and spend it,
// the check Royco's rewritten vault (WrappedVault) ships.
import "../patch/src/test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i.sol";

// Patch verification for finding 46674 (missing permissions check in withdraw and redeem).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i_exp.sol (test_exploit).
//
// Run offline: forge test --offline -vv
contract MissingRedeemPermsPatchTest is Test {
    address internal bob = makeAddr("bob");
    address internal alice = makeAddr("alice");

    function _vaultWithBobDeposit(uint256 amount) internal returns (MockERC20 token, ERC4626i vault) {
        token = new MockERC20("Mock", "MOCK");
        vault = new ERC4626i(token);
        token.mint(bob, amount);
        vm.startPrank(bob);
        token.approve(address(vault), amount);
        vault.deposit(amount, bob);
        vm.stopPrank();
    }

    /// Same attack, patched vault: the Exploit (Alice) redeems Bob's shares without an
    /// allowance. redeem reverts with NotOwnerOfVaultOrApproved, so Bob keeps his shares
    /// and the vault keeps his 1 ether.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC4626i vault = e.vault();
        MockERC20 token = e.token();
        assertEq(vault.balanceOf(e.BOB()), e.AMOUNT(), "setup: bob holds 1 ether of shares");
        assertEq(token.balanceOf(address(vault)), e.AMOUNT(), "setup: vault holds 1 ether");

        vm.expectRevert(ERC4626i.NotOwnerOfVaultOrApproved.selector);
        e.run();

        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(token.balanceOf(address(e)), 0, "attacker holds no underlying");
        assertEq(vault.balanceOf(e.BOB()), e.AMOUNT(), "bob keeps his shares");
        assertEq(vault.totalSupply(), e.AMOUNT(), "no shares burned");
        assertEq(token.balanceOf(address(vault)), e.AMOUNT(), "vault keeps bob's deposit");
    }

    /// withdraw has the same check: a third party without allowance cannot withdraw
    /// Bob's assets, and a partial allowance does not cover a larger amount.
    function test_patched_unapprovedCallersCannotBurnShares() public {
        (MockERC20 token, ERC4626i vault) = _vaultWithBobDeposit(1 ether);

        vm.prank(alice);
        vm.expectRevert(ERC4626i.NotOwnerOfVaultOrApproved.selector);
        vault.withdraw(1 ether, alice, bob);

        vm.prank(bob);
        vault.approve(alice, 0.4 ether);
        vm.prank(alice);
        vm.expectRevert(ERC4626i.NotOwnerOfVaultOrApproved.selector);
        vault.redeem(0.5 ether, alice, bob);

        assertEq(token.balanceOf(alice), 0, "alice got nothing");
        assertEq(vault.balanceOf(bob), 1 ether, "bob keeps his shares");
        assertEq(vault.allowance(bob, alice), 0.4 ether, "allowance untouched");
    }

    /// Honest flows still work: the owner redeems and withdraws his own shares, an approved
    /// spender redeems within its allowance (spent), and an unlimited approval is not spent.
    function test_patched_ownerAndApprovedSpenderCanRedeem() public {
        (MockERC20 token, ERC4626i vault) = _vaultWithBobDeposit(3 ether);

        // Owner redeems to himself: no allowance needed.
        vm.prank(bob);
        assertEq(vault.redeem(1 ether, bob, bob), 1 ether, "owner redeem returns assets");
        assertEq(token.balanceOf(bob), 1 ether, "owner received 1 ether");

        // Approved spender redeems within its allowance; the allowance is spent.
        vm.prank(bob);
        vault.approve(alice, 1.5 ether);
        vm.prank(alice);
        vault.redeem(1 ether, alice, bob);
        assertEq(token.balanceOf(alice), 1 ether, "spender received 1 ether");
        assertEq(vault.allowance(bob, alice), 0.5 ether, "allowance reduced by the shares burned");

        // Unlimited approval: withdraw through the spender, allowance stays max.
        vm.prank(bob);
        vault.approve(alice, type(uint256).max);
        vm.prank(alice);
        vault.withdraw(0.5 ether, alice, bob);
        assertEq(vault.allowance(bob, alice), type(uint256).max, "max allowance not spent");

        // Owner withdraws the rest himself.
        vm.prank(bob);
        vault.withdraw(0.5 ether, bob, bob);

        assertEq(token.balanceOf(bob), 1.5 ether, "bob received 1.5 ether in total");
        assertEq(token.balanceOf(alice), 1.5 ether, "alice received 1.5 ether as approved");
        assertEq(vault.balanceOf(bob), 0, "all shares redeemed");
        assertEq(vault.totalSupply(), 0, "supply back to zero");
        assertEq(token.balanceOf(address(vault)), 0, "vault paid out exactly the deposit");
    }
}
