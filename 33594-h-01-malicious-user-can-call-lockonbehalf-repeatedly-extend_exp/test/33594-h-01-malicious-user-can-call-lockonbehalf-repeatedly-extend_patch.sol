// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LockManager.lockOnBehalf
// only accepts calls from the MigrationManager, the fix Munchables shipped
// (onlyConfiguredContract(StorageKey.MigrationManager)). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.sol";

// Patch verification for finding 33594 (Munchables H-01, lockOnBehalf griefs the
// recipient's unlockTime). The control (the attack succeeds on the original code) is
// the PoC's own test, test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend_exp.sol.
//
// Run offline: forge test --offline -vv
contract LockOnBehalfPatchTest is Test {
    /// Same attack, patched LockManager: the stranger's 1-quantity lockOnBehalf
    /// reverts, so Alice's slot is never touched and she can still shorten her
    /// preferred lock duration.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        LockManager lm = exp.lm();
        address alice = exp.alice();

        vm.expectRevert(bytes("UnauthorisedError"));
        exp.run();

        // Alice's state was never written by the stranger.
        (uint256 qty, uint32 unlockTime, uint32 duration) = lm.lockedTokens(alice, address(0));
        assertEq(qty, 0, "no donation recorded under alice");
        assertEq(unlockTime, 0, "alice's unlockTime untouched");
        assertEq(duration, 0, "alice's lockDuration untouched");

        // The stranger cannot do it directly either.
        vm.expectRevert(bytes("UnauthorisedError"));
        lm.lockOnBehalf(address(0), 1, alice);

        // The call the attack tried to block still succeeds for Alice.
        (bool ok, ) = exp.aliceRelay().relay(abi.encodeWithSelector(LockManager.setLockDuration.selector, uint32(1 hours)));
        assertTrue(ok, "alice can still lower her preferred lock duration");
        (, , duration) = lm.lockedTokens(alice, address(0));
        assertEq(duration, 1 hours, "alice's new duration stored");
    }

    /// The MigrationManager can still lock on behalf of a user, and a user's own
    /// lock / setLockDuration / withdraw flow is unchanged.
    function test_patched_migrationManagerAndOwnLocksStillWork() public {
        LockManager lm = new LockManager();
        address alice = makeAddr("alice");
        address migrationManager = lm.MIGRATION_MANAGER();

        // Migration path: the MigrationManager locks 5 on Alice's behalf.
        vm.prank(migrationManager);
        lm.lockOnBehalf(address(0), 5, alice);
        (uint256 qty, uint32 unlockTime, uint32 duration) = lm.lockedTokens(alice, address(0));
        assertEq(qty, 5, "migrated quantity recorded for alice");
        assertEq(duration, 30 days, "default lock duration applied");
        assertEq(unlockTime, uint32(block.timestamp) + 30 days, "unlockTime set by the migration lock");

        // A user's own flow: set a short duration, lock, wait it out, withdraw.
        address bob = makeAddr("bob");
        vm.startPrank(bob);
        lm.setLockDuration(1 hours);
        lm.lock(address(0), 10);
        (qty, unlockTime, duration) = lm.lockedTokens(bob, address(0));
        assertEq(qty, 10, "bob's own lock recorded");
        assertEq(duration, 1 hours, "bob's chosen duration used");
        assertEq(unlockTime, uint32(block.timestamp) + 1 hours, "bob unlocks after 1 hour");

        vm.expectRevert(bytes("still locked"));
        lm.withdraw(address(0), 10);

        vm.warp(block.timestamp + 1 hours);
        lm.withdraw(address(0), 10);
        vm.stopPrank();
        (qty, , ) = lm.lockedTokens(bob, address(0));
        assertEq(qty, 0, "bob withdrew after his own unlockTime");
    }
}
