// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched Vault: the excess path debits withdrawalPool.raBalance and paBalance
// and does not pay an unbacked excess. Exploit, VaultFixed, and the rest of the
// file are unchanged. The control is the original test file.
import "../patch/src/test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul.sol";

contract Finding41480PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 ra = e.ra();
        Vault vault = e.vault();
        Victim victim = e.victim();
        assertEq(ra.balanceOf(address(vault)), 1000 ether, "setup vault");
        assertEq(ra.balanceOf(address(victim)), 1000 ether, "setup victim");
        assertEq(ra.balanceOf(address(e)), 0, "setup attacker");

        vm.expectRevert(bytes("first redeem paid the whole pool"));
        e.run();

        assertEq(ra.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(ra.balanceOf(address(victim)), 1000 ether, "victim deposit untouched");
        assertEq(ra.balanceOf(address(vault)), 1000 ether, "vault keeps the pool");
        (uint256 raBal, uint256 paBal,,) = vault.withdrawalPool();
        assertEq(raBal, 1000 ether, "raBalance unchanged after revert");
        assertEq(paBal, 1000 ether, "paBalance unchanged after revert");
        assertEq(vault.phantomClaim(), 0, "no stale claim booked");
    }

    function test_patched_eligibleRedeemLeavesTheNextDeposit() public {
        ERC20 ra = new ERC20("Reserve Asset", "RA");
        Vault vault = new Vault(ra);
        ra.mint(address(vault), 1000 ether);
        ra.mint(address(this), 1000 ether);

        uint256 paid = vault.redeemExpired(1000 ether);
        assertEq(paid, 400 ether, "only the eligible slice is paid");
        (uint256 raBal, uint256 paBal,,) = vault.withdrawalPool();
        assertEq(raBal, 600 ether, "raBalance debited");
        assertEq(paBal, 600 ether, "paBalance debited");
        assertEq(ra.balanceOf(address(vault)), 600 ether, "600 RA stays in the vault");
        assertEq(ra.balanceOf(address(this)), 1400 ether, "caller keeps 1000 and receives 400");
        assertEq(vault.userEligible(), 0, "eligibility consumed");

        ra.approve(address(vault), 1000 ether);
        vault.depositNewIssuance(1000 ether);
        assertEq(vault.phantomClaim(), 600 ether, "reserve counts the remaining pool");
        assertEq(ra.balanceOf(address(vault)), 1600 ether, "deposit sits on the remaining pool");

        uint256 second = vault.redeemStale();
        assertEq(second, 600 ether, "only the remaining withdrawal pool is paid");
        assertEq(ra.balanceOf(address(vault)), 1000 ether, "the new deposit is still in the vault");
        assertEq(ra.balanceOf(address(this)), 1000 ether, "caller ends with the original pool, not the deposit");
    }
}
