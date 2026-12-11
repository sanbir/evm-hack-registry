// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LockManager.setLockDuration()
// checks `lastLockTime + _duration` (the value it commits) against the current unlockTime,
// instead of `block.timestamp + _duration`, as the finding's Recommended Mitigation says.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/33595-h-02-invalid-validation-allows-users-to-unlock-early-code4re.sol";

// Patch verification for finding 33595 (Munchables H-02, unlock early via setLockDuration).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/33595-h-02-invalid-validation-allows-users-to-unlock-early-code4re_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnlockEarlyPatchTest is Test {
    uint32 constant NOW = 1_700_000_000;

    /// Same attack, patched LockManager: the first "reduction" setLockDuration(50,001)
    /// now reverts, so the whole run (lock, reductions, early unlock) is rolled back.
    /// The same steps done one by one leave the lock and its unlock time untouched.
    function test_patched_exploitBlocked() public {
        vm.warp(NOW);
        Exploit exp = new Exploit();
        LockManager lm = exp.lm();

        vm.expectRevert(bytes("LockDurationReducedError"));
        exp.run();
        assertEq(lm.quantityOf(address(exp)), 0, "run rolled back: no lock was left behind");

        // The attack's steps, one by one, with this test as Alice.
        lm.lock(100 ether, 100_000, 50_000); // locked 50,000 s ago for 100,000 s
        uint32 unlockTimeStart = lm.unlockTimeOf(address(this));
        assertEq(unlockTimeStart, NOW + 50_000, "50,000 s of the lock remain");

        vm.expectRevert(bytes("LockDurationReducedError"));
        lm.setLockDuration(50_001);
        vm.expectRevert(bytes("LockDurationReducedError"));
        lm.setLockDuration(1);
        assertEq(lm.unlockTimeOf(address(this)), unlockTimeStart, "unlock time not moved earlier");

        vm.expectRevert(bytes("still locked"));
        lm.unlock(100 ether);
        assertEq(lm.quantityOf(address(this)), 100 ether, "tokens stay locked until the original unlock time");
    }

    /// The lock still works for honest users: keeping or extending the duration mid-lock
    /// is accepted (committed from the original lock time), and the tokens unlock at the
    /// new unlock time, not before.
    function test_patched_extendLockAndUnlockAtNewTime() public {
        vm.warp(NOW);
        LockManager lm = new LockManager();
        lm.lock(100 ether, 100_000, 50_000);
        uint32 lastLockTime = lm.lastLockTimeOf(address(this));

        lm.setLockDuration(100_000); // same duration: no change
        assertEq(lm.unlockTimeOf(address(this)), lastLockTime + 100_000, "same duration accepted");

        lm.setLockDuration(150_000); // extension
        assertEq(lm.unlockTimeOf(address(this)), lastLockTime + 150_000, "extension committed from lastLockTime");
        assertEq(lm.preferredDurationOf(address(this)), 150_000, "preferred duration stored");

        vm.warp(lastLockTime + 150_000 - 1);
        vm.expectRevert(bytes("still locked"));
        lm.unlock(100 ether);

        vm.warp(lastLockTime + 150_000);
        lm.unlock(100 ether);
        assertEq(lm.quantityOf(address(this)), 0, "unlocked at the new unlock time");
    }

    /// With no lock, setLockDuration only stores the preferred duration (any value).
    function test_patched_setDurationWithoutLock() public {
        vm.warp(NOW);
        LockManager lm = new LockManager();
        lm.setLockDuration(1);
        assertEq(lm.preferredDurationOf(address(this)), 1, "preferred duration stored");
        assertEq(lm.unlockTimeOf(address(this)), 0, "no lock touched");
    }
}
