// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// PowerCheckpoint.getVotingPowerAtBlock decays a position over its own duration,
// totalTime = position.end - position.start, as the Pashov recommendation for C-08
// asks. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re.sol";

// Patch verification for finding 66162 (C-08: maxLockDuration used as the lock's total time).
// The control (the expired lock takes half the reward on the original code) is the PoC's own
// test, test/66162-c-08-incorrect-lock-duration-causes-extended-voting-power-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66162PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched checkpoint: the expired 7-day lock has 0 votes at its end, so it no
    /// longer ties the year lock and the run's check that it did reverts. Nothing is diverted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        PowerCheckpoint checkpoint = e.checkpoint();

        vm.expectRevert(bytes("expired lock matches a year lock"));
        e.run();

        // The run was rolled back: no reward diverted, nothing paid out.
        assertEq(token.balanceOf(SINK), 0, "nothing diverted");
        assertEq(e.stolen(), 0, "no payout recorded");
        assertEq(token.balanceOf(checkpoint.HONEST()), 0, "no payout to the year lock either");

        // The same state the exploit builds, replayed by hand, now gives the expired lock 0
        // votes and the whole 100 RWA to the year lock.
        Exploit e2 = new Exploit();
        Token t2 = e2.token();
        PowerCheckpoint c2 = e2.checkpoint();
        address shortLocker = address(this);
        c2.lockTokens(shortLocker, 365e18, c2.MIN_LOCK());
        c2.lockTokens(c2.HONEST(), 365e18, c2.MAX_LOCK());
        t2.mint(address(c2), c2.REWARD());

        uint256 shortPower = c2.getVotingPowerAtBlock(shortLocker, c2.MIN_LOCK());
        uint256 yearPower = c2.getVotingPowerAtBlock(c2.HONEST(), c2.MIN_LOCK());
        assertEq(shortPower, 0, "expired 7-day lock has no votes");
        assertEq(yearPower, 358e18, "year lock aged 7 days: 365e18 * 358 / 365");

        (uint256 payShort, uint256 payYear) = c2.distribute();
        assertEq(payShort, 0, "expired lock gets nothing");
        assertEq(payYear, 100e18, "year lock gets the whole reward");
        assertEq(t2.balanceOf(shortLocker), 0, "short locker balance");
        assertEq(t2.balanceOf(c2.HONEST()), 100e18, "year locker balance");
        console2.log("patched powers (short, year) and year-lock payout");
        console2.log(shortPower);
        console2.log(yearPower);
        console2.log(payYear);
    }

    /// Voting power still decays linearly for live locks: it matches the reference
    /// lock.end - lock.start computation at every point, a live short lock keeps a
    /// proportional share, and two equal year locks still split the reward evenly.
    function test_patched_votingPowerDecaysOverOwnDuration() public {
        Token token = new Token();
        PowerCheckpoint checkpoint = new PowerCheckpoint(token);
        address shortLocker = address(0xA11CE);
        uint256 week = checkpoint.MIN_LOCK();
        checkpoint.lockTokens(shortLocker, 365e18, week);
        checkpoint.lockTokens(checkpoint.HONEST(), 365e18, checkpoint.MAX_LOCK());

        // 7-day lock: 7e18 votes at start (365e18 * 7 / 365), 4e18 after 3 days, 0 at expiry.
        assertEq(checkpoint.getVotingPowerAtBlock(shortLocker, 0), 7e18, "short lock at start");
        assertEq(checkpoint.getVotingPowerAtBlock(shortLocker, 3 days), 4e18, "short lock after 3 days");
        assertEq(checkpoint.getVotingPowerAtBlock(shortLocker, week), 0, "short lock at expiry");
        assertEq(checkpoint.getVotingPowerAtBlock(shortLocker, 30 days), 0, "short lock after expiry");

        // Year lock: full 365e18 at start, 358e18 after a week, 0 at its end.
        assertEq(checkpoint.getVotingPowerAtBlock(checkpoint.HONEST(), 0), 365e18, "year lock at start");
        assertEq(checkpoint.getVotingPowerAtBlock(checkpoint.HONEST(), week), 358e18, "year lock after a week");
        assertEq(checkpoint.getVotingPowerAtBlock(checkpoint.HONEST(), 365 days), 0, "year lock at end");

        // The production view now agrees with the reference computation everywhere.
        uint256[5] memory times = [uint256(0), 1 days, 3 days, week, 200 days];
        for (uint256 i; i < times.length; ++i) {
            assertEq(
                checkpoint.getVotingPowerAtBlock(shortLocker, times[i]),
                checkpoint.getVotingPowerFixed(shortLocker, times[i]),
                "short lock matches reference"
            );
            assertEq(
                checkpoint.getVotingPowerAtBlock(checkpoint.HONEST(), times[i]),
                checkpoint.getVotingPowerFixed(checkpoint.HONEST(), times[i]),
                "year lock matches reference"
            );
        }

        // A live 14-day lock still earns its proportional share at t = 7 days: 7e18 of
        // 365e18 total power, so 100e18 * 7 / 365 of the reward.
        token.mint(address(checkpoint), checkpoint.REWARD());
        checkpoint.lockTokens(address(this), 365e18, 14 days);
        (uint256 payLive, uint256 payYear) = checkpoint.distribute();
        assertEq(payLive, uint256(100e18) * 7e18 / 365e18, "live 14-day lock share");
        assertEq(payLive + payYear, 100e18, "full reward paid");
        assertEq(token.balanceOf(address(this)), payLive, "live locker paid");

        // Two equal year locks split evenly, as before the fix.
        Token token2 = new Token();
        PowerCheckpoint c2 = new PowerCheckpoint(token2);
        token2.mint(address(c2), c2.REWARD());
        c2.lockTokens(address(this), 365e18, c2.MAX_LOCK());
        c2.lockTokens(c2.HONEST(), 365e18, c2.MAX_LOCK());
        (uint256 payA, uint256 payH) = c2.distribute();
        assertEq(payA, 50e18, "equal locks: half");
        assertEq(payH, 50e18, "equal locks: other half");
    }
}
