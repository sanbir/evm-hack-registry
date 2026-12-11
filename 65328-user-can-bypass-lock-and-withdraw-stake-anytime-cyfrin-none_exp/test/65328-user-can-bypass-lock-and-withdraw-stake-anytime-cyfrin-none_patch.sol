// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakeManager.migrateToVault()
// reverts with "InvalidMigrationTarget" when the target vault has left, the fix Status
// shipped in status-network-monorepo commit fb6c8ef. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none.sol";

// Patch verification for finding 65328 (lock bypass via leave + migrateToVault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract BypassLockViaMigrationPatchTest is Test {
    uint256 constant STAKE = 1000e18;
    uint256 constant LOCK = 4 * 365 days;

    /// Same attack, patched StakeManager: the empty vault can no longer migrate onto the
    /// vault that has left, so its 4-year lock is never overwritten and nothing is withdrawn.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 snt = e.snt();
        StakeVault locked = e.lockedVault();

        vm.expectRevert(bytes("InvalidMigrationTarget"));
        e.run();
        assertEq(e.withdrawn(), 0, "nothing withdrawn");
        assertEq(snt.balanceOf(address(e)), 0, "attacker holds no SNT");

        // The same steps one by one (as the Exploit, which owns both vaults), to show the
        // state the fix protects: after leave() the stake sits in the locked vault, still locked.
        snt.mint(address(e), STAKE);
        vm.startPrank(address(e));
        snt.approve(address(locked), STAKE);
        locked.stake(STAKE, LOCK);
        uint256 lockUntil = locked.lockUntil();
        assertEq(lockUntil, block.timestamp + LOCK, "4-year lock set");
        locked.leave(address(e));
        (,,,, bool hasLeft) = e.manager().vaultData(address(locked));
        assertTrue(hasLeft, "locked vault has left");

        StakeVault empty = e.emptyVault();
        vm.expectRevert(bytes("InvalidMigrationTarget"));
        empty.migrateToVault(address(locked));

        assertEq(locked.lockUntil(), lockUntil, "lock not overwritten");
        assertEq(locked.depositedBalance(), STAKE, "deposited balance kept");
        vm.expectRevert(bytes("locked"));
        locked.withdraw(snt, STAKE, address(e));
        vm.stopPrank();

        assertEq(snt.balanceOf(address(locked)), STAKE, "stake stays in the locked vault");
        assertEq(snt.balanceOf(address(e)), 0, "attacker got nothing");
    }

    /// Honest migration still works: a staked vault that has not left can move its lock and
    /// deposited balance to a fresh vault of the same owner, and the lock still applies there.
    function test_patched_migrationToFreshVaultStillWorks() public {
        (MockERC20 snt, StakeManager manager, StakeVault from, StakeVault to) = _setup();
        from.stake(STAKE, LOCK);
        uint256 lockUntil = from.lockUntil();

        from.migrateToVault(address(to));

        assertEq(to.lockUntil(), lockUntil, "lock carried over");
        assertEq(to.depositedBalance(), STAKE, "deposited balance carried over");
        (uint256 staked,,,,) = manager.vaultData(address(from));
        assertEq(staked, 0, "source vault data cleared");
        vm.expectRevert(bytes("locked"));
        to.withdraw(snt, STAKE, address(this));
    }

    /// leave() still works: the stake goes back to the vault and can be withdrawn once the
    /// lock has expired.
    function test_patched_leaveAndWithdrawAfterLockStillWork() public {
        (MockERC20 snt, StakeManager manager, StakeVault vault,) = _setup();
        vault.stake(STAKE, LOCK);
        vault.leave(address(this));

        (uint256 staked,,,, bool hasLeft) = manager.vaultData(address(vault));
        assertEq(staked, 0, "unstaked");
        assertTrue(hasLeft, "hasLeft set");
        assertEq(snt.balanceOf(address(vault)), STAKE, "stake returned to the vault");

        vm.warp(vault.lockUntil());
        vault.withdraw(snt, STAKE, address(this));
        assertEq(snt.balanceOf(address(this)), STAKE, "withdrawn after the lock");
    }

    function _setup() internal returns (MockERC20 snt, StakeManager manager, StakeVault a, StakeVault b) {
        snt = new MockERC20();
        MockERC20 reward = new MockERC20();
        manager = new StakeManager(snt, reward);
        a = new StakeVault(manager, snt, address(this));
        b = new StakeVault(manager, snt, address(this));
        manager.registerVault(address(a), address(this));
        manager.registerVault(address(b), address(this));
        snt.mint(address(this), STAKE);
        snt.approve(address(a), STAKE);
    }
}
