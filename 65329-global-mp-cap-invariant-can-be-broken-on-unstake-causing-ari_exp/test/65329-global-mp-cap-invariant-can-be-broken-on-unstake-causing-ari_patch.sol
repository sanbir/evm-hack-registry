// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the global MP accrual
// (_totalMP() with its `totalMaxMP - totalMPAccrued` clamp) is removed from
// _updateGlobalState(), and unstake() no longer adjusts totalMPAccrued / totalMaxMP,
// as Status did in status-network-monorepo commits 3cf0d1f and 56a7b64. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it does.
import "../patch/src/test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari.sol";

// Patch verification for finding 65329 (global MP cap broken on unstake -> underflow DoS).
// The control (the DoS happens on the original code) is the PoC's own test,
// test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari_exp.sol.
//
// Run: forge test --offline -vv
contract GlobalMpCapUnstakePatchTest is Test {
    address constant VAULT_A = address(0xA);
    address constant VAULT_B = address(0xB);

    /// Same run, patched StakeManager: unstake leaves the global aggregates alone, so the
    /// run's own check that the invariant broke reverts; replaying every step by hand,
    /// updateGlobalState() succeeds, even from the state that bricks the vulnerable code.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        StakeManager sm = exploit.sm();

        vm.expectRevert(bytes("invariant not broken after unstake"));
        exploit.run();
        assertFalse(exploit.invariantBroken(), "no broken invariant recorded");
        assertFalse(exploit.dosDemonstrated(), "no DoS recorded");

        // Replay the run's steps one by one against the same patched StakeManager.
        sm.seedVault(VAULT_A, 100e18, 10e18, 100e18);
        sm.seedVault(VAULT_B, 100e18, 100e18, 100e18);
        sm.setGlobals(200e18, 200e18, block.timestamp);
        sm.unstake(VAULT_A, 100e18);
        assertEq(sm.totalMPAccrued(), 200e18, "unstake leaves totalMPAccrued alone");
        assertEq(sm.totalMaxMP(), 200e18, "unstake leaves totalMaxMP alone");
        assertEq(sm.totalStaked(), 100e18, "A's 100e18 left totalStaked");

        // The run's "time advance": lastMPUpdatedTime = 0. The global update must not revert.
        sm.setGlobals(sm.totalMPAccrued(), sm.totalMaxMP(), 0);
        vm.warp(block.timestamp + 30 days);
        sm.updateGlobalState();
        assertEq(sm.lastMPUpdatedTime(), block.timestamp, "global update went through");

        // Even the exact state the vulnerable unstake produces (190e18 accrued > 100e18 max)
        // no longer bricks the global update: nothing subtracts totalMaxMP - totalMPAccrued.
        sm.setGlobals(190e18, 100e18, 0);
        vm.warp(block.timestamp + 1);
        sm.updateGlobalState();
        assertEq(sm.lastMPUpdatedTime(), block.timestamp, "no underflow DoS");

        // And the protocol flows keep working: B can still unstake.
        sm.unstake(VAULT_B, 100e18);
        assertEq(sm.totalStaked(), 0, "B unstaked");
    }

    /// Honest flow on the patched StakeManager: partial and full unstakes reduce the vault's
    /// balance, accrued MP and MP cap pro rata, and the global update keeps running.
    function test_patched_unstakeAndGlobalUpdateStillWork() public {
        StakeManager sm = new StakeManager();
        sm.seedVault(VAULT_A, 100e18, 10e18, 100e18);

        sm.unstake(VAULT_A, 40e18);
        (uint256 staked, uint256 mpAccrued, uint256 maxMP) = sm.vaultData(VAULT_A);
        assertEq(staked, 60e18, "staked after partial unstake");
        assertEq(mpAccrued, 6e18, "40% of accrued MP removed");
        assertEq(maxMP, 60e18, "40% of the MP cap removed");
        assertEq(sm.totalStaked(), 60e18, "totalStaked after partial unstake");

        vm.warp(block.timestamp + 365 days);
        sm.updateGlobalState();
        assertEq(sm.lastMPUpdatedTime(), block.timestamp, "global update after a year");

        vm.expectRevert(bytes("bal"));
        sm.unstake(VAULT_A, 61e18);

        sm.unstake(VAULT_A, 60e18);
        (staked, mpAccrued, maxMP) = sm.vaultData(VAULT_A);
        assertEq(staked, 0, "fully unstaked");
        assertEq(mpAccrued, 0, "no MP left");
        assertEq(maxMP, 0, "no MP cap left");
        assertEq(sm.totalStaked(), 0, "totalStaked back to 0");

        vm.warp(block.timestamp + 1 days);
        sm.updateGlobalState();
        assertEq(sm.lastMPUpdatedTime(), block.timestamp, "global update with nothing staked");
    }
}
