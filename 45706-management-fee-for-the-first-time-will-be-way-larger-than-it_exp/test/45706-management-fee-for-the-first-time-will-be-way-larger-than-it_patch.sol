// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): deposit() collects the
// management fee before it mints, as Teahouse's shipped TeaVaultAmbient.deposit() does.
// On an empty vault that first collection charges 0 and starts the fee clock.
// Everything else, including the Exploit and the attack it runs, is the vulnerable file.
import {Exploit, TeaVaultAmbient} from "../patch/src/test/45706-management-fee-for-the-first-time-will-be-way-larger-than-it.sol";

// Patch verification for finding 45706 (first management fee charged since unix time 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45706-management-fee-for-the-first-time-will-be-way-larger-than-it_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45706PatchTest is Test {
    address constant MANAGER = 0x1111111111111111111111111111111111111111;
    uint256 constant T0 = 1784893842; // same unix time as the PoC and the Playground replay

    /// Same attack, patched vault: the first collection mints no fee shares, so the
    /// exploit's own "fee exceeds the deposit" check reverts and nothing is minted to the manager.
    function test_patched_exploitBlocked() public {
        vm.warp(T0);
        Exploit e = new Exploit();
        TeaVaultAmbient vault = e.vault();
        assertEq(vault.lastCollectManagementFee(), 0, "setup: clock still at 0, as in the attack");

        vm.expectRevert(bytes("fee exceeds the deposit"));
        e.run();

        // The same deposit + collect, step by step, with the result kept: the depositor
        // is not diluted and the manager receives nothing.
        vm.prank(address(e));
        vault.deposit();
        vm.prank(address(e));
        uint256 fee = vault.collect();
        assertEq(fee, 0, "no fee in the open block");
        assertEq(vault.fairFee(), 0, "fair fee is 0");
        assertEq(vault.balanceOf(MANAGER), 0, "manager minted nothing");
        assertEq(vault.balanceOf(address(e)), 1000 ether, "depositor holds the whole supply");
        assertEq(vault.totalSupply(), 1000 ether, "supply is just the deposit");
        emit log_named_uint("feeMinted", fee);
    }

    /// The fee still works: the clock starts at the first deposit (not at deploy, not at 0),
    /// and a year later the 1% fee is charged on the deposit, equal to the openedAt-based fair fee.
    function test_patched_feeAccruesFromFirstDeposit() public {
        vm.warp(T0);
        TeaVaultAmbient vault = new TeaVaultAmbient(false);

        vm.warp(T0 + 30 days); // vault sits empty for a month: no one to charge
        vault.deposit();
        assertEq(vault.balanceOf(MANAGER), 0, "empty-vault collection charged 0");
        assertEq(vault.lastCollectManagementFee(), T0 + 30 days, "clock starts at the first deposit");

        vm.warp(T0 + 30 days + 365 days);
        uint256 fee = vault.collect();
        // 1000e18 * (1e4 * Y) / (1e6 * Y - 1e4 * Y) = 1e25 / 990000, rounded up
        assertEq(fee, 10101010101010101011, "1% for one year");
        assertEq(vault.balanceOf(MANAGER), fee, "manager received the fee");
        assertEq(vault.totalSupply(), 1000 ether + fee, "supply = deposit + fee");
        emit log_named_uint("oneYearFee", fee);
    }
}
