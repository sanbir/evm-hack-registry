// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LockUpManager._newAccountSameLocks
// merges the migrated locks into the locks already on `newAddress` ordered by lock time,
// as Cyfrin recommended, instead of appending them at the end. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve.sol";

// Patch verification for finding 63779 (Remora resolveUser lock migration grief).
// The control (the grief succeeds on the original code) is the PoC's own test,
// test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_exp.sol::test_exploit.
//
// Run offline: cd 63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_exp && forge test --offline -vv
contract LockMigrationGriefPatchTest is Test {
    address constant OLD_USER = address(0x01d);
    address constant NEW_USER = address(0x02e);
    uint32 constant LOCK_TIME = 365 days;
    uint32 constant QUART = 365 days / 4;
    uint32 constant NOW_T = uint32(2_000_000_000);

    /// Same attack, patched manager: the matured migrated lock is no longer hidden behind the
    /// grief lock, so the PoC's own harm check (`availableTokens(NEW_USER) == 0`) fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("grief failed: matured locks still available"));
        e.run();

        // The same steps, replayed outside the reverting run(), show the harm is gone.
        LockUpManager locks = new LockUpManager(LOCK_TIME);
        locks.mintLocked(OLD_USER, 1, NOW_T - LOCK_TIME); // fully matured
        locks.mintLocked(OLD_USER, 1, NOW_T - 3 * QUART);
        locks.mintLocked(OLD_USER, 1, NOW_T - 2 * QUART);
        locks.mintLocked(OLD_USER, 1, NOW_T - QUART);
        locks.setTimeNow(NOW_T);
        assertEq(locks.availableTokens(OLD_USER), 1, "setup: one matured lock");

        locks.mintLocked(NEW_USER, 1, NOW_T); // the frontrun donation
        locks.resolveUser(OLD_USER, NEW_USER);

        assertEq(locks.availableTokens(NEW_USER), 1, "matured migrated lock still available");
        assertEq(locks.lockCount(NEW_USER), 5, "1 grief + 4 migrated");
        (uint32 t0,) = locks.lockAt(NEW_USER, 0);
        (uint32 t4,) = locks.lockAt(NEW_USER, 4);
        assertEq(t0, NOW_T - LOCK_TIME, "matured lock is first");
        assertEq(t4, NOW_T, "grief lock moved to the back");

        // Each migrated lock unlocks on its own schedule; the donation only at its own expiry.
        locks.setTimeNow(NOW_T + QUART);
        assertEq(locks.availableTokens(NEW_USER), 2, "after 1 quarter");
        locks.setTimeNow(NOW_T + 2 * QUART);
        assertEq(locks.availableTokens(NEW_USER), 3, "after 2 quarters");
        locks.setTimeNow(NOW_T + 3 * QUART);
        assertEq(locks.availableTokens(NEW_USER), 4, "after 3 quarters");
        locks.setTimeNow(NOW_T + LOCK_TIME);
        assertEq(locks.availableTokens(NEW_USER), 5, "donation matures last");
        assertEq(locks.balanceOf(NEW_USER), 5, "balance migrated");
        assertEq(locks.tokensLockedOf(NEW_USER), 5, "locked total migrated");
    }

    /// A clean resolve (no prior locks on newAddress) keeps the old schedule, and the migrated
    /// tokens can be transferred out once matured.
    function test_patched_cleanResolveKeepsScheduleAndTransfers() public {
        LockUpManager locks = new LockUpManager(LOCK_TIME);
        locks.mintLocked(OLD_USER, 2, NOW_T - LOCK_TIME);
        locks.mintLocked(OLD_USER, 3, NOW_T - QUART);
        locks.setTimeNow(NOW_T);

        locks.resolveUser(OLD_USER, NEW_USER);
        assertEq(locks.lockCount(OLD_USER), 0, "old user cleared");
        assertEq(locks.balanceOf(OLD_USER), 0, "old balance moved");
        assertEq(locks.lockCount(NEW_USER), 2, "two locks migrated");
        (uint32 t0, uint32 a0) = locks.lockAt(NEW_USER, 0);
        (uint32 t1, uint32 a1) = locks.lockAt(NEW_USER, 1);
        assertEq(t0, NOW_T - LOCK_TIME, "order kept (0)");
        assertEq(a0, 2, "amount kept (0)");
        assertEq(t1, NOW_T - QUART, "order kept (1)");
        assertEq(a1, 3, "amount kept (1)");
        assertEq(locks.availableTokens(NEW_USER), 2, "matured lock available");

        address recipient = address(0xbeef);
        vm.prank(NEW_USER);
        locks.transfer(recipient, 2);
        assertEq(locks.balanceOf(NEW_USER), 3, "sender balance");
        assertEq(locks.balanceOf(recipient), 2, "recipient balance");
        assertEq(locks.tokensLockedOf(NEW_USER), 3, "matured lock consumed");
        assertEq(locks.availableTokens(NEW_USER), 0, "rest still locked");
    }

    /// Locks already on newAddress are interleaved with the migrated ones by time.
    function test_patched_mergeInterleavesExistingLocks() public {
        LockUpManager locks = new LockUpManager(LOCK_TIME);
        locks.mintLocked(OLD_USER, 1, 100);
        locks.mintLocked(OLD_USER, 2, 300);
        locks.mintLocked(OLD_USER, 3, 500);
        locks.mintLocked(NEW_USER, 10, 200);
        locks.mintLocked(NEW_USER, 20, 400);

        locks.resolveUser(OLD_USER, NEW_USER);

        assertEq(locks.lockCount(NEW_USER), 5, "all locks kept");
        uint32[5] memory times = [uint32(100), 200, 300, 400, 500];
        uint32[5] memory amounts = [uint32(1), 10, 2, 20, 3];
        for (uint16 i = 0; i < 5; ++i) {
            (uint32 t, uint32 a) = locks.lockAt(NEW_USER, i);
            assertEq(t, times[i], "time order");
            assertEq(a, amounts[i], "amount follows its lock");
        }
        assertEq(locks.tokensLockedOf(NEW_USER), 36, "locked total");

        locks.setTimeNow(350 + LOCK_TIME);
        assertEq(locks.availableTokens(NEW_USER), 13, "locks up to t=300 matured");
    }
}
