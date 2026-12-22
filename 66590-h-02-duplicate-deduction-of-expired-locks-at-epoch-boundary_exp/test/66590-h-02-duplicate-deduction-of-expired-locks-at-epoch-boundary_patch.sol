// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LockManager.decayBias only
// subtracts the expired-lock bucket of a boundary when time has elapsed up to it
// (duration > 0), the Pashov recommendation. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary.sol";

// Patch verification for finding 66590 (Regnum Aurum LockManager H-02).
// The control (the double deduction happens on the original code) is the PoC's own test,
// test/66590-h-02-duplicate-deduction-of-expired-locks-at-epoch-boundary_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66590PatchTest is Test {
    address internal constant VOTER = address(0xB0B);

    /// Same run, patched LockManager: the walk from week 1 to week 2 keeps the 100 active
    /// lock in the base, so the exploit's check that the base was zeroed fails and the
    /// vote decays to 133, below the 140 counterparty.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LockManager locks = e.locks();

        vm.expectRevert(bytes("active lock base was deducted twice down to 0"));
        e.run();

        // The run was rolled back: nothing recorded.
        assertEq(e.buggyBias(), 0, "no inflated bias recorded");
        assertEq(e.buggyBase(), 0, "no result recorded");

        // The same walk on the patched decayBias now decays.
        uint256 week = locks.WEEK();
        (int128 bias, uint256 base) = locks.decayBias(VOTER, 158, 100, week, week * 2);
        assertEq(base, 100, "the active 100 stays in the base");
        assertEq(bias, 133, "158 - 100 * 1 week / 4 weeks");
        assertLt(bias, 140, "loses to the 140 counterparty");
        console2.log("patched bias after week 1 -> week 2");
        console2.logInt(bias);
    }

    /// Honest decay still works: a bucket is subtracted when the walk crosses its boundary,
    /// and two checkpoints split exactly on that boundary give the same result as one walk.
    function test_patched_decayAcrossBoundaryStillDeductsExpiredLocks() public {
        LockManager locks = new LockManager();
        uint256 week = locks.WEEK();
        // 200 locked; 100 of it expires at week 1.
        locks.setExpired(VOTER, week, 100);

        // One walk from day 3 to week 2: 200 * 4 days / 28 days = 28, then 100 * 7 / 28 = 25.
        (int128 oneWalk, uint256 oneBase) = locks.decayBias(VOTER, 1000, 200, 3 days, week * 2);
        assertEq(oneBase, 100, "the expiring 100 is subtracted once at week 1");
        assertEq(oneWalk, 1000 - 28 - 25, "decays on 200 then on 100");

        // Checkpoint exactly on the boundary, then continue from it.
        (int128 firstBias, uint256 firstBase) = locks.decayBias(VOTER, 1000, 200, 3 days, week);
        assertEq(firstBase, 100, "first walk subtracts the bucket at week 1");
        assertEq(firstBias, 1000 - 28, "first walk decays on 200");
        (int128 secondBias, uint256 secondBase) = locks.decayBias(VOTER, firstBias, firstBase, week, week * 2);
        assertEq(secondBase, oneBase, "same base as one walk");
        assertEq(secondBias, oneWalk, "same bias as one walk");

        // The patched decayBias matches the file's reference fairDecay.
        (int128 refBias, uint256 refBase) = locks.fairDecay(VOTER, firstBias, firstBase, week, week * 2);
        assertEq(secondBias, refBias, "matches fairDecay");
        assertEq(secondBase, refBase, "matches fairDecay base");

        // A lock with no expiry bucket decays linearly.
        (int128 plain, uint256 plainBase) = locks.decayBias(address(0xCAFE), 1000, 280, 0, week * 4);
        assertEq(plainBase, 280, "nothing expires");
        assertEq(plain, 1000 - 280, "280 over the full 4-week max time");
    }
}
