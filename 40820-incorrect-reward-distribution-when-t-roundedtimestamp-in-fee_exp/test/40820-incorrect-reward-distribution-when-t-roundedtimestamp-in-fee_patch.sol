// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeDistributor
// _checkpointTotalSupply breaks when t >= roundedTimestamp, so the open week
// is not written. Everything else is the vulnerable file, including Exploit.
import "../patch/src/test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.sol";

// Patch verification for finding 40820 (FeeDistributor writes veSupply when
// t == roundedTimestamp). The control (Bob is paid 3 ether on the original code)
// is the PoC's own test,
// test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeDistributorEpochPatchTest is Test {
    uint256 internal constant WEEK = 7 days;

    /// Same run, patched distributor: the boundary checkpoint does not store
    /// veSupply[0] = 100 ether, so the run's check for that stale write reverts
    /// and Bob is not paid 3 RWD.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeDistributor fd = e.fd();
        MockReward reward = e.reward();
        Bob bob = e.bob();
        ZeroLocker locker = e.locker();

        assertEq(reward.balanceOf(address(fd)), 10 ether, "setup pot");
        assertEq(fd.veSupply(0), 0, "setup supply");

        vm.expectRevert(bytes("premature veSupply write"));
        e.run();

        // The run rolled back at the stale-write check. Bob was not paid.
        assertEq(reward.balanceOf(address(bob)), 0, "bob unpaid");
        assertEq(fd.claimed(address(bob)), 0, "nothing claimed");
        assertEq(fd.veSupply(0), 0, "week supply not frozen");
        assertEq(fd.timeCursor(), 0, "cursor unmoved");
        assertEq(reward.balanceOf(address(fd)), 10 ether, "pot intact");
        assertEq(locker.totalSupply(), 0, "locks rolled back");
        console2.log("patched run reverted; bob RWD");
        console2.log(reward.balanceOf(address(bob)));
    }

    /// A checkpoint at the epoch boundary leaves the open week empty. After both
    /// locks, checkpointing the completed week records supply 400 and Bob's claim
    /// is 0.75 ether (300/400 of 1 ether), not the stale 3 ether. A sole locker
    /// checkpointed the same way receives the whole reward.
    function test_patched_completedWeekPaysHonestShare() public {
        ZeroLocker locker = new ZeroLocker();
        MockReward reward = new MockReward();
        FeeDistributor fd = new FeeDistributor(locker, reward);
        Alice alice = new Alice();
        Bob bob = new Bob();
        reward.mint(address(fd), 10 ether);

        alice.lock(locker, 100 ether);
        assertEq(locker.totalSupply(), 100 ether, "alice supply");

        // Exact boundary, and any timestamp still inside that week: do not write.
        bob.checkpoint(fd, 0);
        assertEq(fd.veSupply(0), 0, "boundary writes nothing");
        assertEq(fd.timeCursor(), 0, "cursor stays");
        bob.checkpoint(fd, 3 days);
        assertEq(fd.veSupply(0), 0, "mid-week writes nothing");

        bob.lock(locker, 300 ether);
        assertEq(locker.totalSupply(), 400 ether, "supply 400");
        bob.checkpoint(fd, 0);
        assertEq(fd.veSupply(0), 0, "open week still empty");

        // Week 0 has ended. The checkpoint records the supply after both locks.
        bob.checkpoint(fd, WEEK);
        assertEq(fd.veSupply(0), 400 ether, "completed week supply");
        assertEq(fd.veSupply(WEEK), 0, "next week not written");
        assertEq(fd.timeCursor(), WEEK, "cursor at the open week");

        fd.depositReward(0, 1 ether);
        uint256 bobReward = bob.claim(fd, 0);
        assertEq(bobReward, 0.75 ether, "300/400 of 1 ether");
        assertEq(reward.balanceOf(address(bob)), 0.75 ether, "bob paid");
        assertEq(fd.claimed(address(bob)), 0.75 ether, "claimed marker");
        // The single-claim demo zeros the pot accounting; Alice's 0.25 stays unclaimed.
        assertEq(reward.balanceOf(address(fd)), 10 ether - 0.75 ether, "rest stays");
        uint256 aliceShare = (1 ether * locker.balanceOf(address(alice))) / fd.veSupply(0);
        assertEq(aliceShare, 0.25 ether, "alice 100/400");

        console2.log("honest bob reward");
        console2.log(bobReward);
        console2.log("veSupply week0");
        console2.log(fd.veSupply(0));

        // A sole locker, checkpointed only after the week ends, is paid in full.
        ZeroLocker locker2 = new ZeroLocker();
        MockReward reward2 = new MockReward();
        FeeDistributor fd2 = new FeeDistributor(locker2, reward2);
        Alice alice2 = new Alice();
        reward2.mint(address(fd2), 1 ether);
        alice2.lock(locker2, 100 ether);
        fd2.checkpointTotalSupply(WEEK);
        assertEq(fd2.veSupply(0), 100 ether, "sole supply");
        assertEq(fd2.timeCursor(), WEEK, "sole cursor");
        fd2.depositReward(0, 1 ether);
        uint256 alicePaid = fd2.claim(address(alice2), 0);
        assertEq(alicePaid, 1 ether, "sole locker takes the week");
        assertEq(reward2.balanceOf(address(alice2)), 1 ether, "alice paid in full");
        assertEq(reward2.balanceOf(address(fd2)), 0, "pot empty");
    }
}
