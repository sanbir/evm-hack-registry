// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingReward.getRewardForPeriod()
// reverts with PeriodNotStarted while _period > getCurrentPeriod(), the check Pashov Audit
// Group recommended for C-03. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/58067-c-03-incentive-rewards-may-be-stolen-pashov-audit-group-none.sol";

// Patch verification for finding 58067 (KittenSwap C-03, future-period incentives claimable).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58067-c-03-incentive-rewards-may-be-stolen-pashov-audit-group-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58067PatchTest is Test {
    uint256 constant AMOUNT = 500_000_000; // 500 USDC

    /// Same attack, patched VotingReward: the claim of the still-open next period reverts,
    /// so the whole run() is rolled back and Bob is paid nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        USDC usdc = e.usdc();
        VotingReward rewards = e.rewards();

        vm.expectRevert(VotingReward.PeriodNotStarted.selector);
        e.run();

        assertEq(e.stolen(), 0, "attacker recorded nothing stolen");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker was paid nothing");
        assertEq(usdc.balanceOf(address(rewards)), 0, "nothing left the reward contract");
    }

    /// The attack's steps without the rollback: Alice's 500 USDC stays in VotingReward
    /// after Bob's early claim reverts, and a later voter is still paid its share once the
    /// period has started.
    function test_patched_earlyClaimRevertsAndIncentiveStays() public {
        vm.warp(1);
        USDC usdc = new USDC();
        Voter voter = new Voter();
        VeKitten ve = new VeKitten();
        VotingReward rewards = new VotingReward(voter, ve);
        Victim alice = new Victim();
        Victim carol = new Victim();
        uint256 bobId = 1;
        uint256 carolId = 2;
        uint256 period = rewards.getCurrentPeriod() + 1;

        voter.setWhitelisted(address(usdc), true);
        ve.setOwner(bobId, address(this)); // this test is Bob
        ve.setOwner(carolId, address(carol));
        usdc.mint(address(alice), AMOUNT);
        alice.fund(rewards, usdc, AMOUNT);
        voter.castVote(rewards, 100, bobId);
        assertEq(rewards.earned(period, bobId, address(usdc)), AMOUNT, "Bob alone would be owed 500");

        vm.expectRevert(VotingReward.PeriodNotStarted.selector);
        rewards.getRewardForPeriod(period, bobId, address(usdc));
        assertEq(usdc.balanceOf(address(this)), 0, "Bob was paid nothing");
        assertEq(usdc.balanceOf(address(rewards)), AMOUNT, "incentive stays in VotingReward");

        // Carol votes 300 later in the same (still open) period.
        carol.vote(voter, rewards, 300, carolId);

        vm.warp(7 days); // period is now the current one: voting into it is closed
        rewards.getRewardForPeriod(period, bobId, address(usdc));
        carol.claim(rewards, period, carolId, address(usdc));

        assertEq(usdc.balanceOf(address(this)), 125_000_000, "Bob: 500 * 100 / 400");
        assertEq(usdc.balanceOf(address(carol)), 375_000_000, "Carol: 500 * 300 / 400");
        assertEq(usdc.balanceOf(address(rewards)), 0, "incentive fully distributed");
    }

    /// Claims of the current and past periods still work, and a second claim pays nothing.
    function test_patched_currentAndPastPeriodClaimsStillWork() public {
        vm.warp(1);
        USDC usdc = new USDC();
        Voter voter = new Voter();
        VeKitten ve = new VeKitten();
        VotingReward rewards = new VotingReward(voter, ve);
        Victim alice = new Victim();
        uint256 tokenId = 7;
        ve.setOwner(tokenId, address(alice));
        voter.setWhitelisted(address(usdc), true);
        usdc.mint(address(this), 2 * AMOUNT);
        usdc.approve(address(rewards), type(uint256).max);

        // Period 1: funded and voted during period 0.
        rewards.incentivize(address(usdc), AMOUNT);
        alice.vote(voter, rewards, 50, tokenId);

        // Period 2: funded and voted during period 1.
        vm.warp(7 days);
        rewards.incentivize(address(usdc), AMOUNT);
        alice.vote(voter, rewards, 50, tokenId);

        // Period 1 is now current: claimable. Period 2 is still ahead: not claimable.
        alice.claim(rewards, 1, tokenId, address(usdc));
        assertEq(usdc.balanceOf(address(alice)), AMOUNT, "current period paid");
        vm.expectRevert(VotingReward.PeriodNotStarted.selector);
        alice.claim(rewards, 2, tokenId, address(usdc));

        // Later, both are past/current: period 2 pays, period 1 cannot be paid twice.
        vm.warp(21 days);
        alice.claim(rewards, 2, tokenId, address(usdc));
        alice.claim(rewards, 1, tokenId, address(usdc));
        assertEq(usdc.balanceOf(address(alice)), 2 * AMOUNT, "both periods paid exactly once");
        assertEq(usdc.balanceOf(address(rewards)), 0, "nothing left");
    }
}
