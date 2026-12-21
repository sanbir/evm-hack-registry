// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _beforeWithdraw
// loads RedeemRequest as storage, so the assets/shares decrements persist.
// That is the memory-to-storage change Blueberry shipped in commit a50d636.
// Everything else is byte-for-byte the vulnerable file, including Exploit.
import {
    Exploit,
    HyperEvmVault,
    Escrow,
    MiniUSDC,
    Victim,
    Errors
} from "../patch/src/test/61457-h-04-malicious-users-may-block-other-withdrawals-pashov-audi.sol";

// Patch verification for finding 61457 (H-04): _beforeWithdraw decremented a
// memory copy of the redeem request and never wrote it back. The control (the
// attack succeeds on the original code) is the PoC's own test,
// test/61457-h-04-malicious-users-may-block-other-withdrawals-pashov-audi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61457PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant REQ = 1_000e6;

    /// Same attack, patched vault: the first withdraw clears the stored request,
    /// so the second withdraw reverts and the honest depositor can still be paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniUSDC usdc = e.usdc();
        Escrow escrow = e.escrow();
        HyperEvmVault vault = e.vault();
        Victim victim = e.victim();

        vm.expectRevert(Errors.WITHDRAW_TOO_LARGE.selector);
        e.run();

        // run() is atomic: the revert rolls the whole attack back.
        assertEq(usdc.balanceOf(SINK), 0, "sink recorded no frozen magnitude");
        assertEq(e.attackerWithdrawn(), 0, "run() recorded no over-withdraw");
        assertFalse(e.victimBlocked(), "run() recorded no victim block");
        assertEq(usdc.balanceOf(address(escrow)), 0, "escrow untouched after revert");

        // Replay the same deposits, requests and withdraws without the PoC's
        // stale-request assertions.
        usdc.mint(address(e), 2_000e6);
        usdc.mint(address(victim), REQ);
        vm.prank(address(e));
        usdc.approve(address(vault), type(uint256).max);

        victim.deposit(REQ);
        victim.requestRedeem(REQ);

        vm.startPrank(address(e));
        vault.deposit(2_000e6);
        vault.requestRedeem(REQ);
        vault.withdraw(REQ, REQ);
        vm.stopPrank();

        (uint64 storedAssets, uint256 storedShares) = vault.redeemRequestOf(address(e));
        assertEq(storedAssets, 0, "first withdraw cleared request.assets");
        assertEq(storedShares, 0, "first withdraw cleared request.shares");
        assertEq(usdc.balanceOf(address(e)), REQ, "attacker received the reserved 1000");
        assertEq(usdc.balanceOf(address(escrow)), REQ, "escrow still holds the honest reservation");

        vm.prank(address(e));
        vm.expectRevert(Errors.WITHDRAW_TOO_LARGE.selector);
        vault.withdraw(REQ, REQ);

        assertEq(usdc.balanceOf(address(e)), REQ, "second withdraw paid nothing");
        assertEq(usdc.balanceOf(address(escrow)), REQ, "escrow still holds the honest reservation");

        victim.withdraw(REQ, REQ);
        assertEq(usdc.balanceOf(address(victim)), REQ, "honest depositor withdrew the reserved 1000");
        assertEq(usdc.balanceOf(address(escrow)), 0, "escrow paid out the remaining reservation");
        (uint64 victimAssets, uint256 victimShares) = vault.redeemRequestOf(address(victim));
        assertEq(victimAssets, 0, "honest request.assets cleared");
        assertEq(victimShares, 0, "honest request.shares cleared");
    }

    /// Honest redeem still works: a full withdraw pays out, clears the request,
    /// leftover shares can be transferred, and a second user can still redeem.
    function test_patched_redeemClearsRequestAndPaysOut() public {
        MiniUSDC usdc = new MiniUSDC();
        Escrow escrow = new Escrow(usdc);
        HyperEvmVault vault = new HyperEvmVault(usdc, escrow);
        escrow.setVault(address(vault));

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address carol = address(0xCA201);

        usdc.mint(alice, 2_000e6);
        usdc.mint(bob, REQ);

        vm.startPrank(alice);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(2_000e6);
        vault.requestRedeem(REQ);
        vault.withdraw(500e6, 500e6);
        vm.stopPrank();

        (uint64 assetsLeft, uint256 sharesLeft) = vault.redeemRequestOf(alice);
        assertEq(assetsLeft, 500e6, "partial withdraw decremented request.assets");
        assertEq(sharesLeft, 500e6, "partial withdraw decremented request.shares");
        assertEq(usdc.balanceOf(alice), 500e6, "partial withdraw paid 500");
        assertEq(usdc.balanceOf(address(escrow)), 500e6, "escrow still holds the unpaid half");

        vm.prank(alice);
        vault.withdraw(500e6, 500e6);
        (assetsLeft, sharesLeft) = vault.redeemRequestOf(alice);
        assertEq(assetsLeft, 0, "full redeem cleared request.assets");
        assertEq(sharesLeft, 0, "full redeem cleared request.shares");
        assertEq(usdc.balanceOf(alice), REQ, "alice received the requested 1000");
        assertEq(vault.balanceOf(alice), REQ, "alice still holds the unrequested 1000 shares");

        vm.prank(alice);
        vault.transfer(carol, REQ);
        assertEq(vault.balanceOf(carol), REQ, "cleared request no longer blocks share transfer");
        assertEq(vault.balanceOf(alice), 0, "alice transferred the leftover shares");

        vm.startPrank(bob);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(REQ);
        vault.requestRedeem(REQ);
        vault.withdraw(REQ, REQ);
        vm.stopPrank();

        assertEq(usdc.balanceOf(bob), REQ, "second depositor redeemed 1000");
        (uint64 bobAssets, uint256 bobShares) = vault.redeemRequestOf(bob);
        assertEq(bobAssets, 0, "bob request.assets cleared");
        assertEq(bobShares, 0, "bob request.shares cleared");
        assertEq(usdc.balanceOf(address(escrow)), 0, "escrow paid both honest redeems");

        vm.prank(bob);
        vm.expectRevert(Errors.WITHDRAW_TOO_LARGE.selector);
        vault.withdraw(REQ, REQ);
    }
}
