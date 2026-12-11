// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Gauge sets votingReward in its
// constructor (Pashov H-01's recommendation) and, once the voting reward has pulled the
// fees, clears `held` instead of also booking them as claimable from the gauge.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and run().
import "../patch/src/test/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.sol";

// Patch verification for finding 58068 (votingReward never set on Gauge).
// The control (fees stuck, claim pays 0 on the original code) is the PoC's own test,
// test/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_exp.sol.
//
// Run offline: forge test --offline -vv
contract VotingRewardSetPatchTest is Test {
    uint256 constant FEES = 1000 ether;

    /// Same run, patched Gauge: the fee notification succeeds and pays the 1000 out, so
    /// run()'s own `require(votingReward == 0)` fails and the whole run reverts. Replaying
    /// the run's calls step by step shows where the fees go: to the depositor, not stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Gauge gauge = e.gauge();
        MockToken token = e.token();
        assertTrue(address(gauge.votingReward()) != address(0), "votingReward set at construction");

        vm.expectRevert(bytes("reward was set"));
        e.run();

        // The same calls run() makes, one by one, with the Exploit as the depositor.
        gauge.pullFees(FEES);
        assertEq(token.balanceOf(address(gauge)), FEES, "1000 of pair fees pulled in");
        gauge.forwardFees();
        assertEq(token.balanceOf(address(e)), FEES, "depositor received the 1000");
        assertEq(token.balanceOf(address(gauge)), 0, "nothing left in the gauge");
        assertEq(gauge.held(), 0, "held cleared");
        assertEq(gauge.claim(address(e)), 0, "no second payout from the gauge");
        assertEq(token.balanceOf(address(e)), FEES, "depositor still holds exactly 1000");
    }

    /// Honest use: a gauge deployed by a depositor forwards every round of fees to it,
    /// and forwardFees with nothing held is a harmless no-op.
    function test_patched_feesForwardedEveryRound() public {
        MockToken token = new MockToken();
        Gauge gauge = new Gauge(address(token));
        address reward = address(gauge.votingReward());
        assertEq(Reward(reward).depositor(), address(this), "voting reward pays the deployer");

        gauge.pullFees(300 ether);
        gauge.forwardFees();
        assertEq(token.balanceOf(address(this)), 300 ether, "round 1 paid");

        gauge.pullFees(700 ether);
        gauge.forwardFees();
        assertEq(token.balanceOf(address(this)), 1000 ether, "round 2 paid");

        gauge.forwardFees(); // held == 0: nothing to forward
        assertEq(token.balanceOf(address(this)), 1000 ether, "no-op round");
        assertEq(token.balanceOf(address(gauge)), 0, "gauge empty");
        assertEq(token.allowance(address(gauge), reward), 0, "allowance fully used");
    }
}
