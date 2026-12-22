// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit, RewardToken, EpochLocker, Bob} from
    "../patch/src/test/66591-h-03-global-epoch-index-corruption-from-subtractfromepochend.sol";

/// Patched EpochLocker: _subtractFromEpochEndLocked pops an epoch from globalEpochEnds only when
/// totalLockedAtEpochEnd[epochEnd] is 0 after the subtraction (Pashov H-03 recommendation).
/// The control (attack succeeds on the original code) is the PoC's own test,
/// test_exploit_alice_takes_200_and_bob_gets_0 in 66591-..._exp.sol.
contract Finding66591PatchTest is Test {
    uint256 constant OLD_EPOCH = 1000;
    uint256 constant NEW_EPOCH = 2000;

    /// Same Exploit contract, same constructor setup, same run() call against the patched locker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EpochLocker locker = e.locker();
        RewardToken reward = e.reward();

        // run() extends Alice's lock, both claim, then asserts the shared epoch was removed.
        // With the fix epoch 1000 stays in the index, so that assertion reverts and rolls back the run.
        vm.expectRevert(bytes("shared epoch removed"));
        e.run();

        // Nothing was paid out: the pot is intact and nobody holds the reward token.
        assertEq(reward.balanceOf(address(locker)), 200, "locker keeps the 200 pot");
        assertEq(reward.balanceOf(address(e)), 0, "alice did not take the pot");
        assertEq(reward.balanceOf(address(e.bob())), 0, "bob not paid either (run rolled back)");
        assertEq(e.aliceGot(), 0, "aliceGot unset");
        assertEq(locker.totalSupply(), 200, "supply still counts both locks");
    }

    /// The attack's own steps, without the PoC's final asserts: after Alice's extendLock the
    /// shared epoch stays indexed, totalSupply equals the users' locks, and each claim is pro-rata.
    function test_patched_extendLockKeepsSharedEpoch_proRataClaims() public {
        RewardToken reward = new RewardToken();
        EpochLocker locker = new EpochLocker(reward, false);
        Bob bob = new Bob();
        reward.mint(address(this), 200);
        reward.approve(address(locker), 200);
        locker.lock(address(bob), 100, OLD_EPOCH);
        locker.lock(address(this), 100, OLD_EPOCH);
        locker.notifyReward(200);

        locker.extendLock(100, OLD_EPOCH, NEW_EPOCH);

        assertEq(locker.totalLockedAtEpochEnd(OLD_EPOCH), 100, "bob still at epoch 1000");
        assertEq(locker.totalLockedAtEpochEnd(NEW_EPOCH), 100, "alice moved to epoch 2000");
        assertEq(locker.globalEpochCount(), 2, "shared epoch kept in the index");
        assertEq(locker.globalEpochEnds(0), OLD_EPOCH, "epoch 1000 still indexed");
        assertEq(locker.globalEpochEnds(1), NEW_EPOCH, "epoch 2000 appended");
        assertEq(locker.totalSupply(), 200, "supply equals the sum of user locks");

        uint256 aliceGot = locker.claim();
        uint256 bobGot = bob.claim(locker);
        emit log_named_uint("alice paid", aliceGot);
        emit log_named_uint("bob paid", bobGot);
        assertEq(aliceGot, 100, "alice pro-rata");
        assertEq(bobGot, 100, "bob pro-rata");
        assertEq(reward.balanceOf(address(locker)), 0, "pot fully and fairly distributed");
    }

    /// When the last user leaves an epoch its aggregate reaches 0 and the epoch is still removed,
    /// so the index keeps no empty entries.
    function test_patched_lastExitStillPopsEmptyEpoch() public {
        RewardToken reward = new RewardToken();
        EpochLocker locker = new EpochLocker(reward, false);
        locker.lock(address(this), 100, OLD_EPOCH);
        assertEq(locker.globalEpochCount(), 1);

        locker.extendLock(100, OLD_EPOCH, NEW_EPOCH);

        assertEq(locker.totalLockedAtEpochEnd(OLD_EPOCH), 0, "epoch 1000 empty");
        assertEq(locker.globalEpochCount(), 1, "empty epoch popped");
        assertEq(locker.globalEpochEnds(0), NEW_EPOCH, "only epoch 2000 remains");
        assertEq(locker.totalSupply(), 100, "supply = the single lock");
    }
}
