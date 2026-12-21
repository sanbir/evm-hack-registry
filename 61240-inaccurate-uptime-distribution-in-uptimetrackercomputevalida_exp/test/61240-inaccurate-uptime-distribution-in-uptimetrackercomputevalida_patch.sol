// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): computeValidatorUptime
// credits only epochs marked active and divides by that count. Everything else is
// byte-for-byte the vulnerable file, including UptimeTrackerFixed. Exploit records
// the scenario's active epoch at deploy so the same run() can read that flag.
import "../patch/src/test/61240-inaccurate-uptime-distribution-in-uptimetrackercomputevalida.sol";

// Patch verification for finding 61240 (uptime split across inactive epochs).
// The control (the even split pays 500 on the original code) is the PoC's own test,
// test/61240-inaccurate-uptime-distribution-in-uptimetrackercomputevalida_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61240PatchTest is Test {
    address internal constant VALIDATOR = 0x1111111111111111111111111111111111111111;

    /// Same run, patched tracker: the inactive epoch stays 0 and the active epoch
    /// gets 100 seconds, so payout is 900 and the run's 50/50 check reverts.
    function test_patched_exploitBlocked() public {
        vm.warp(1_000_000);
        Exploit e = new Exploit();
        uint48 currentEpoch = e.tracker().epochNow();
        uint48 lowEpoch = currentEpoch - 2;
        uint48 highEpoch = currentEpoch - 1;

        vm.prank(VALIDATOR);
        vm.expectRevert(bytes("low uptime"));
        e.run();

        // run() rolled back: the 50/50 split never landed and the validator was not paid 500.
        assertEq(e.paid(), 0, "run did not record the short 500");
        assertEq(e.tracker().uptimeOf(lowEpoch), 0, "inactive epoch stayed empty");
        assertEq(e.tracker().uptimeOf(highEpoch), 0, "compute rolled back with the revert");
        assertEq(e.token().balanceOf(VALIDATOR), 0, "validator not paid");
        assertEq(e.token().balanceOf(address(e.rewards())), 0, "rewards mint rolled back");
    }

    /// Honest attribution: only the active epoch is credited, and payout is the fair 900.
    function test_patched_activeEpochGetsFullUptime() public {
        vm.warp(1_000_000);
        uint256 nowTs = block.timestamp < 200 ? 200 : block.timestamp;
        uint48 currentEpoch = uint48(nowTs / 100);
        uint48 lowEpoch = currentEpoch - 2;
        uint48 highEpoch = currentEpoch - 1;

        RewardToken token = new RewardToken();
        UptimeMessage message = new UptimeMessage();
        UptimeTracker tracker = new UptimeTracker(message);
        Rewards rewards = new Rewards(token, tracker);
        tracker.setActiveInEpoch(highEpoch, true);
        tracker.seed(uint256(lowEpoch) * 100);
        rewards.setRate(lowEpoch, 1 ether);
        rewards.setRate(highEpoch, 9 ether);
        token.mint(address(rewards), 900 ether);
        tracker.computeValidatorUptime();

        vm.prank(VALIDATOR);
        uint256 paid = rewards.payout(lowEpoch, 2);

        assertEq(tracker.uptimeOf(lowEpoch), 0, "inactive epoch gets nothing");
        assertEq(tracker.uptimeOf(highEpoch), 100, "active epoch gets the full 100 seconds");
        assertEq(paid, 900 ether, "fair payout");
        assertEq(token.balanceOf(VALIDATOR), 900 ether, "validator");
        assertEq(token.balanceOf(address(rewards)), 0, "no shortfall");
    }

    /// A validator active in both elapsed epochs still receives an even split of the 100 seconds.
    function test_patched_bothActiveEpochsSplitEvenly() public {
        vm.warp(1_000_000);
        uint256 nowTs = block.timestamp < 200 ? 200 : block.timestamp;
        uint48 currentEpoch = uint48(nowTs / 100);
        uint48 lowEpoch = currentEpoch - 2;
        uint48 highEpoch = currentEpoch - 1;

        RewardToken token = new RewardToken();
        UptimeMessage message = new UptimeMessage();
        UptimeTracker tracker = new UptimeTracker(message);
        Rewards rewards = new Rewards(token, tracker);
        tracker.setActiveInEpoch(lowEpoch, true);
        tracker.setActiveInEpoch(highEpoch, true);
        tracker.seed(uint256(lowEpoch) * 100);
        rewards.setRate(lowEpoch, 1 ether);
        rewards.setRate(highEpoch, 9 ether);
        token.mint(address(rewards), 500 ether);
        tracker.computeValidatorUptime();

        vm.prank(VALIDATOR);
        uint256 paid = rewards.payout(lowEpoch, 2);

        assertEq(tracker.uptimeOf(lowEpoch), 50, "first active epoch");
        assertEq(tracker.uptimeOf(highEpoch), 50, "second active epoch");
        assertEq(paid, 500 ether, "even split across two active epochs");
        assertEq(token.balanceOf(VALIDATOR), 500 ether, "validator");
        assertEq(token.balanceOf(address(rewards)), 0, "rewards emptied");
    }
}
