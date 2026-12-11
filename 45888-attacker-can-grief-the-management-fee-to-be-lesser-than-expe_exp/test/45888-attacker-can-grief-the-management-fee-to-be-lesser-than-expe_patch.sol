// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeVault.takeFees() writes
// feesUpdatedAt only when a fee was minted, the fix VaultCraft shipped in its later
// AsyncVault deployments (`if (mgmtFee > 0) fees.feesUpdatedAt = uint64(block.timestamp);`).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import {FeeVault, Exploit} from "../patch/src/test/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe.sol";

// Patch verification for finding 45888 (a flat takeFees call resets the management-fee clock).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeClockPatchTest is Test {
    address constant FEE_RECIPIENT = address(0xFEEE);

    /// Same attack, patched vault: the flat call no longer moves the clock, so the second
    /// takeFees mints the full one-second fee and the Exploit's "fee stays 0" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeVault grief = e.grief();
        FeeVault control = e.control();

        vm.expectRevert(bytes("grief still zero"));
        e.run();

        // The revert rolled everything back. Replay the attacker's three calls step by step
        // and check the fee recipient is not griefed.
        assertEq(grief.takeFees(), 0, "flat call mints nothing");
        assertEq(grief.feesUpdatedAt(), 0, "flat call leaves the fee clock alone");
        grief.accrueYield();
        uint256 griefed = grief.takeFees();

        control.accrueYield();
        uint256 honest = control.takeFees();

        emit log_named_decimal_uint("griefed vault fee after flat call", griefed, 18);
        emit log_named_decimal_uint("control vault fee (no flat call)", honest, 18);
        assertGt(griefed, 1000 ether, "griefed vault still charges the management fee");
        assertEq(griefed, honest, "flat call no longer reduces the fee");
        assertEq(grief.balanceOf(FEE_RECIPIENT), control.balanceOf(FEE_RECIPIENT), "recipient made whole");
        assertEq(grief.feesUpdatedAt(), uint64(block.timestamp), "clock moves when the fee is minted");
    }

    /// The fee clock still works for honest use: a minted fee advances it, an immediate
    /// repeat charges nothing (no double charge), and time spent flat is charged once
    /// the share value rises again.
    function test_patched_feeClockStillAccrues() public {
        FeeVault v = new FeeVault();
        uint256 startAssets = v.totalAssets();

        vm.warp(100);
        v.accrueYield();
        uint256 fee1 = v.takeFees();
        assertEq(fee1, (startAssets + 1 ether) * 100 / v.YEAR(), "100 seconds of management fee");
        assertEq(v.feesUpdatedAt(), 100, "clock advanced on mint");

        assertEq(v.takeFees(), 0, "same block, flat value: nothing more");
        assertEq(v.feesUpdatedAt(), 100, "flat call keeps the clock");

        vm.warp(250);
        assertEq(v.takeFees(), 0, "flat value at t=250: no fee yet");
        assertEq(v.feesUpdatedAt(), 100, "clock still at the last mint");

        v.accrueYield();
        uint256 fee2 = v.takeFees();
        assertEq(fee2, v.totalAssets() * 150 / v.YEAR(), "all 150 seconds since the last mint are charged");
        assertEq(v.feesUpdatedAt(), 250, "clock advanced on the second mint");
        assertEq(v.feeMinted(), fee1 + fee2, "fee shares accounted");
        assertEq(v.balanceOf(FEE_RECIPIENT), fee1 + fee2, "fee recipient credited");
    }
}
