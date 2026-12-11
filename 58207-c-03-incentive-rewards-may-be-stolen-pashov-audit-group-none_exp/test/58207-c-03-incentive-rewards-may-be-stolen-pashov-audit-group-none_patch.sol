// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingReward.getRewardForPeriod
// now requires `_period <= getCurrentPeriod()`, so the next period, which is still
// collecting votes and incentives, cannot be claimed. Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/58207-c-03-incentive-rewards-may-be-stolen-pashov-audit-group-none.sol";

// Patch verification for finding 58207 (KittenSwap C-03, incentive rewards may be stolen).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58207-c-03-incentive-rewards-may-be-stolen-pashov-audit-group-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58207PatchTest is Test {
    uint256 internal constant INCENTIVE = 500e6;
    uint256 internal constant VOTES = 100;
    uint256 internal constant ATTACKER_ID = 1;
    uint256 internal constant CAROL_ID = 2;

    /// Same attack, patched VotingReward: the claim of the still-open period reverts,
    /// so the incentive stays in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        // The PoC's run() as-is: its claim of period X reverts and rolls the run back.
        vm.expectRevert(bytes("future period"));
        e.run();
        assertEq(e.attackerProfit(), 0, "run rolled back: no profit recorded");

        // The same calls step by step, so the victim's pool can be checked afterwards.
        VotingReward vr = e.vuln();
        MiniToken usdc = e.usdc();
        uint256 x = vr.getCurrentPeriod() + 1; // the still-open period X

        // 1) Alice seeds 500 USDC for period X.
        usdc.mint(address(e.alice()), INCENTIVE);
        e.alice().seed(vr, usdc, INCENTIVE);
        // 2) The attacker votes 100 into period X.
        e.voter().castVote(vr, VOTES, ATTACKER_ID);
        assertEq(vr.earned(x, ATTACKER_ID, address(usdc)), INCENTIVE, "sole voter would be owed 100%");
        // 3) The attacker (owner of veNFT #1) claims period X at once: blocked.
        vm.expectRevert(bytes("future period"));
        vm.prank(address(e));
        vr.getRewardForPeriod(x, ATTACKER_ID, address(usdc));

        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(usdc.balanceOf(address(vr)), INCENTIVE, "pool keeps the 500 USDC incentive");
        assertFalse(vr.isRewardClaimed(x, ATTACKER_ID, address(usdc)), "claim not booked");
    }

    /// Honest flow: once period X has started, both voters claim their pro-rata
    /// share (250 USDC each) and a second claim pays nothing.
    function test_patched_votersSplitIncentiveOncePeriodStarts() public {
        Exploit e = new Exploit();
        VotingReward vr = e.vuln();
        MiniToken usdc = e.usdc();
        HonestVictim carol = e.carol();
        uint256 x = vr.getCurrentPeriod() + 1;

        usdc.mint(address(e.alice()), INCENTIVE);
        e.alice().seed(vr, usdc, INCENTIVE);
        e.voter().castVote(vr, VOTES, ATTACKER_ID);
        e.voter().castVote(vr, VOTES, CAROL_ID);

        // Still before X: Carol cannot claim either.
        vm.expectRevert(bytes("future period"));
        carol.claim(vr, x, CAROL_ID, address(usdc));

        // Period X begins: its votes and incentives are final.
        vm.warp(x * vr.WEEK());
        assertEq(vr.getCurrentPeriod(), x, "period X is current");

        vm.prank(address(e));
        vr.getRewardForPeriod(x, ATTACKER_ID, address(usdc));
        carol.claim(vr, x, CAROL_ID, address(usdc));

        assertEq(usdc.balanceOf(address(e)), INCENTIVE / 2, "voter #1 gets 250 USDC");
        assertEq(usdc.balanceOf(address(carol)), INCENTIVE / 2, "Carol gets her 250 USDC");
        assertEq(usdc.balanceOf(address(vr)), 0, "pool fully and fairly paid out");

        // A past period stays claimable, but only once.
        vm.warp((x + 1) * vr.WEEK());
        carol.claim(vr, x, CAROL_ID, address(usdc));
        assertEq(usdc.balanceOf(address(carol)), INCENTIVE / 2, "no double claim");
    }
}
