// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakedUSH.deposit()
// reverts with ZeroShares() when the deposit prices to zero shares, before the
// assets are pulled in. Everything else is the vulnerable file, including the
// Exploit and the attack it runs.
import {
    Exploit,
    StakedUSH,
    MiniToken
} from "../patch/src/test/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t.sol";

// Patch verification for finding 62715 (first deposit gets zero shares after a
// direct USH transfer). The control (the attack locks 100 USH on the original
// code) is the PoC's own test,
// test/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract FirstDepositZeroSharesPatchTest is Test {
    address internal constant VICTIM = 0x0000000000000000000000000000000000000B0b;

    uint256 internal constant DONATION = 100 ether;
    uint256 internal constant DEPOSIT = 100 ether;

    /// Same attack, patched vault: the donation-poisoned first deposit reverts,
    /// so the whole run() is rolled back and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(StakedUSH.ZeroShares.selector);
        e.run();

        // run() was rolled back: no vault, no lock recorded.
        assertEq(e.vaultAddr(), address(0), "run() rolled back");
        assertEq(e.lockedUsh(), 0, "nothing locked");
    }

    /// The same donation scenario step by step, with a real victim account: the
    /// victim's deposit reverts and the victim keeps all 100 USH.
    function test_patched_donatedVaultDepositKeepsVictimFunds() public {
        MiniToken ush = new MiniToken("USH", "USH");
        StakedUSH vault = new StakedUSH(address(ush));

        ush.mint(address(this), DONATION);
        ush.transfer(address(vault), DONATION);

        ush.mint(VICTIM, DEPOSIT);
        vm.startPrank(VICTIM);
        ush.approve(address(vault), DEPOSIT);
        vm.expectRevert(StakedUSH.ZeroShares.selector);
        vault.deposit(DEPOSIT, VICTIM);
        vm.stopPrank();

        assertEq(ush.balanceOf(VICTIM), DEPOSIT, "victim keeps 100 USH");
        assertEq(ush.balanceOf(address(vault)), DONATION, "vault holds only the donation");
        assertEq(vault.totalSupply(), 0, "no shares minted");
        assertEq(vault.balanceOf(VICTIM), 0, "victim has no shares and lost nothing");
    }

    /// Honest users: the first deposit into an untouched vault mints 1:1, a second
    /// deposit mints its proportional share, and a deposit large enough to price
    /// to at least one share still works after a donation.
    function test_patched_depositsStillMintShares() public {
        MiniToken ush = new MiniToken("USH", "USH");
        StakedUSH vault = new StakedUSH(address(ush));
        address alice = address(0xA11CE);
        address bob = address(0xB0B2);

        ush.mint(alice, DEPOSIT);
        vm.startPrank(alice);
        ush.approve(address(vault), DEPOSIT);
        uint256 aliceShares = vault.deposit(DEPOSIT, alice);
        vm.stopPrank();
        // 100e18 * (0 + 1) / (0 + 1) = 100e18
        assertEq(aliceShares, DEPOSIT, "first deposit mints 1:1");
        assertEq(vault.balanceOf(alice), DEPOSIT, "alice holds 100e18 shares");

        ush.mint(bob, 50 ether);
        vm.startPrank(bob);
        ush.approve(address(vault), 50 ether);
        uint256 bobShares = vault.deposit(50 ether, bob);
        vm.stopPrank();
        // 50e18 * (100e18 + 1) / (100e18 + 1) = 50e18
        assertEq(bobShares, 50 ether, "second deposit mints proportionally");
        assertEq(vault.totalSupply(), 150 ether, "total supply 150e18");
        assertEq(ush.balanceOf(address(vault)), 150 ether, "vault holds 150 USH");

        // After a 100 USH donation into a fresh vault, a 300 USH first deposit
        // prices to 300e18 * 1 / (100e18 + 1) = 2 shares (> 0): accepted.
        MiniToken ush2 = new MiniToken("USH", "USH");
        StakedUSH vault2 = new StakedUSH(address(ush2));
        ush2.mint(address(this), DONATION);
        ush2.transfer(address(vault2), DONATION);
        ush2.mint(alice, 300 ether);
        vm.startPrank(alice);
        ush2.approve(address(vault2), 300 ether);
        uint256 s = vault2.deposit(300 ether, alice);
        vm.stopPrank();
        assertEq(s, 2, "nonzero share deposit accepted");
        assertEq(vault2.balanceOf(alice), 2, "alice holds 2 shares");
    }
}
