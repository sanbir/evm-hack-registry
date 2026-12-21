// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultE4626Impl.commit
// subtracts the pending deposit from a larger pending withdrawal before zeroing
// the deposit, the ordering Burve shipped in commit c14995d. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    Diamond,
    MiniToken,
    MiniVault,
    VaultTemp
} from "../patch/src/test/56952-burve-incorrect-netting-logic-leads-to-excessive-withdrawal-amounts.sol";

// Patch verification for finding 56952 (incorrect netting in VaultE4626Impl.commit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56952-burve-incorrect-netting-logic-leads-to-excessive-withdrawal-amounts_exp.sol.
//
// Run offline: forge test --offline -vv
contract Burve56952PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant BACKING = 1000e18;
    uint256 internal constant PENDING_DEPOSIT = 100e18;
    uint256 internal constant PENDING_WITHDRAW = 300e18;

    /// Same run, patched commit: netting reduces the withdrawal to 200e18, so the
    /// exploit's check that it withdrew the full 300e18 fails and nothing is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = e.marker();
        MiniVault vault = e.vault();
        MiniToken asset = e.asset();
        Diamond diamond = e.diamond();

        vm.expectRevert(bytes("netting unexpectedly applied"));
        e.run();

        // The run was rolled back: no excess marked, vault and diamond still empty.
        assertEq(marker.balanceOf(SINK), 0, "nothing marked at sink");
        assertEq(asset.balanceOf(address(vault)), 0, "vault not seeded after revert");
        assertEq(diamond.totalVaultShares(), 0, "shares unchanged after revert");
        assertEq(e.excessWithdrawn(), 0, "excess not recorded");
        assertEq(e.actualWithdrawn(), 0, "withdrawal not recorded");
    }

    /// Honest commit flows through the patched netting: a larger withdrawal nets
    /// against the pending deposit, and the other commit shapes still work.
    function test_patched_commitNetsAndStillMovesAssets() public {
        (MiniToken asset, MiniVault vault, Diamond diamond) = _seeded();

        // Previously buggy shape: deposit 100e18, withdraw 300e18 -> net withdraw 200e18.
        asset.mint(address(diamond), PENDING_DEPOSIT);
        VaultTemp memory netWithdraw;
        netWithdraw.vars[0] = BACKING;
        netWithdraw.vars[1] = PENDING_DEPOSIT;
        netWithdraw.vars[2] = PENDING_WITHDRAW;
        diamond.doCommit(netWithdraw);
        assertEq(asset.balanceOf(address(vault)), 800e18, "nets to a 200e18 withdrawal");
        assertEq(diamond.totalVaultShares(), 800e18, "shares drop by the net 200e18");
        // Vault pays the 200e18 withdrawal to the diamond; the 100e18 pending deposit stays idle.
        assertEq(asset.balanceOf(address(diamond)), 300e18, "idle deposit plus net withdrawal");

        // Deposit larger than withdrawal: deposit 300e18, withdraw 100e18 -> net deposit 200e18.
        (asset, vault, diamond) = _seeded();
        asset.mint(address(diamond), 300e18);
        VaultTemp memory netDeposit;
        netDeposit.vars[0] = BACKING;
        netDeposit.vars[1] = 300e18;
        netDeposit.vars[2] = 100e18;
        diamond.doCommit(netDeposit);
        assertEq(asset.balanceOf(address(vault)), 1200e18, "net deposit of 200e18");
        assertEq(diamond.totalVaultShares(), 1200e18, "shares rise by the net deposit");
        assertEq(asset.balanceOf(address(diamond)), 100e18, "unnetted 100e18 stays idle");

        // Deposit only.
        (asset, vault, diamond) = _seeded();
        asset.mint(address(diamond), 50e18);
        VaultTemp memory depositOnly;
        depositOnly.vars[0] = BACKING;
        depositOnly.vars[1] = 50e18;
        diamond.doCommit(depositOnly);
        assertEq(asset.balanceOf(address(vault)), 1050e18, "deposit-only lands in the vault");
        assertEq(diamond.totalVaultShares(), 1050e18, "shares after deposit-only");

        // Withdraw only.
        (asset, vault, diamond) = _seeded();
        VaultTemp memory withdrawOnly;
        withdrawOnly.vars[0] = BACKING;
        withdrawOnly.vars[2] = 50e18;
        diamond.doCommit(withdrawOnly);
        assertEq(asset.balanceOf(address(vault)), 950e18, "withdraw-only leaves the vault");
        assertEq(diamond.totalVaultShares(), 950e18, "shares after withdraw-only");

        // Perfect net: equal pending amounts, commit returns without moving assets.
        (asset, vault, diamond) = _seeded();
        asset.mint(address(diamond), 25e18);
        VaultTemp memory perfect;
        perfect.vars[0] = BACKING;
        perfect.vars[1] = 25e18;
        perfect.vars[2] = 25e18;
        diamond.doCommit(perfect);
        assertEq(asset.balanceOf(address(vault)), BACKING, "perfect net moves nothing");
        assertEq(diamond.totalVaultShares(), BACKING, "perfect net leaves shares");
        assertEq(asset.balanceOf(address(diamond)), 25e18, "perfect-net deposit stays idle");
    }

    function _seeded() internal returns (MiniToken asset, MiniVault vault, Diamond diamond) {
        asset = new MiniToken("Burve Vault Asset", "bASSET");
        vault = new MiniVault(asset);
        diamond = new Diamond();
        asset.mint(address(this), BACKING);
        asset.approve(address(vault), type(uint256).max);
        vault.deposit(BACKING, address(diamond));
        diamond.initVault(address(asset), address(vault), BACKING, BACKING);
    }
}
