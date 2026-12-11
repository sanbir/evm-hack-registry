// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the Gauge constructor sets
// `votingReward` on initialization, as the Pashov Audit Group recommendation asks, so it
// is never address(0). The file adds a minimal `VotingReward` double for the gauge to
// point at. Everything else, including the Exploit and the run it performs, is
// byte-for-byte the vulnerable file.
import "../patch/src/test/58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.sol";

// Patch verification for finding 58208 (KittenSwap H-01: `votingReward` not set on `Gauge`).
// The control (fee distribution reverts on the original code) is the PoC's own test,
// test/58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58208PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant FEES = 100e18;

    /// Same run, patched gauge: notifyRewardAmount() no longer reverts, so the run's
    /// check that it did revert fails and nothing is recorded as stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Gauge gauge = e.vuln();
        MiniToken token0 = e.token0();
        Pair pair = e.pair();

        // The pointer is set on initialization: a deployed contract, not address(0).
        address vr = address(gauge.votingReward());
        assertTrue(vr != address(0), "votingReward set");
        assertGt(vr.code.length, 0, "votingReward has code");

        vm.expectRevert(bytes("notifyRewardAmount did not revert - votingReward call succeeded"));
        e.run();

        // The run was rolled back: no stuck fees recorded at the sink.
        assertEq(e.marker().balanceOf(SINK), 0, "nothing recorded as stuck");
        assertFalse(e.notifyReverted(), "no revert recorded");

        // The same state the run builds (100e18 of fees accrued in the pair) now
        // distributes: the fees leave the pair and reach the voting reward.
        token0.mint(address(pair), FEES);
        pair.setFees(FEES, 0);
        gauge.notifyRewardAmount();
        assertEq(token0.balanceOf(address(pair)), 0, "no fees stuck in the pair");
        assertEq(token0.balanceOf(vr), FEES, "fees forwarded to votingReward");
        assertEq(VotingReward(vr).rewards(address(token0)), FEES, "booked for voters");
        console2.log("fees forwarded to votingReward");
        console2.log(token0.balanceOf(vr));
    }

    /// The patched gauge forwards both tokens' fees, every epoch, and only the gauge
    /// can notify its voting reward.
    function test_patched_feesForwardedToVotingReward() public {
        MiniToken t0 = new MiniToken("T0", "T0");
        MiniToken t1 = new MiniToken("T1", "T1");
        Pair pair = new Pair(address(t0), address(t1));
        Gauge gauge = new Gauge(address(pair));
        VotingReward vr = VotingReward(address(gauge.votingReward()));
        assertEq(vr.gauge(), address(gauge), "reward bound to its gauge");

        // Epoch 1: fees in both tokens.
        t0.mint(address(pair), 40e18);
        t1.mint(address(pair), 7e18);
        pair.setFees(40e18, 7e18);
        gauge.notifyRewardAmount();
        assertEq(t0.balanceOf(address(vr)), 40e18, "token0 fees forwarded");
        assertEq(t1.balanceOf(address(vr)), 7e18, "token1 fees forwarded");
        assertEq(t0.balanceOf(address(gauge)), 0, "gauge keeps nothing");
        assertEq(t1.balanceOf(address(gauge)), 0, "gauge keeps nothing");

        // Epoch 2: a later call works again (no permanent brick), and no fees is a no-op.
        t0.mint(address(pair), 5e18);
        pair.setFees(5e18, 0);
        gauge.notifyRewardAmount();
        gauge.notifyRewardAmount();
        assertEq(vr.rewards(address(t0)), 45e18, "token0 booked across epochs");
        assertEq(vr.rewards(address(t1)), 7e18, "token1 booked");

        // Only the gauge may push rewards into its voting reward.
        vm.expectRevert(bytes("NotGauge"));
        vr.notifyRewardAmount(address(t0), 1);
    }
}
