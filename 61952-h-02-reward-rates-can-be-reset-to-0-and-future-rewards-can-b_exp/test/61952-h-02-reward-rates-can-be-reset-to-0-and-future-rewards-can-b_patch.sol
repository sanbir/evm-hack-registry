// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter._distribute
// returns when the gauge has no votes for the supplied period, as Pashov Audit
// Group recommended for H-02. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/61952-h-02-reward-rates-can-be-reset-to-0-and-future-rewards-can-b.sol";

// Patch verification for finding 61952 (H-02): a past-period distribute with
// zero gauge votes must not reset the Algebra eternal-farming reward rate.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61952-h-02-reward-rates-can-be-reset-to-0-and-future-rewards-can-b_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61952PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant EMISSIONS = 1000 ether;

    /// Same attack, patched Voter: distribute(4) returns without notifying the
    /// gauge, so the run's check that the rate was reset to 0 reverts. Replaying
    /// the same two distributes outside run() shows the period-6 rate surviving.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EternalVirtualPool pool = e.virtualPool();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("reward rate was not reset to 0"));
        e.run();

        // The run was rolled back: nothing funded, nothing marked.
        assertEq(pool.rewardRate0(), 0, "rolled back: rate still 0");
        assertEq(pool.rewardReserve0(), 0, "rolled back: reserve still 0");
        assertEq(marker.balanceOf(SINK), 0, "rolled back: sink holds 0");

        // The same steps (legit period-6 distribute, then the period-4 attack).
        Exploit e2 = new Exploit();
        EternalVirtualPool pool2 = e2.virtualPool();
        Voter voter2 = e2.voter();
        AlgebraGauge gauge2 = e2.gauge();

        voter2.distribute(6, address(gauge2));
        uint128 rateAfterLegit = pool2.rewardRate0();
        assertGt(rateAfterLegit, 0, "legit distribution set a positive rate");
        assertEq(pool2.rewardReserve0(), EMISSIONS, "pool funded with 1000e18");

        voter2.distribute(4, address(gauge2));
        assertEq(pool2.rewardRate0(), rateAfterLegit, "attack left the reward rate unchanged");
        assertEq(pool2.rewardReserve0(), EMISSIONS, "funded rewards still in the pool");
        assertEq(e2.marker().balanceOf(SINK), 0, "no stranded magnitude marked");

        emit log_named_uint("reward rate after legit distribution", rateAfterLegit);
        emit log_named_uint("reward rate after blocked attack", pool2.rewardRate0());
        emit log_named_uint("reserve after blocked attack", pool2.rewardReserve0());
    }

    /// Honest flow: a current-period distribution still funds the gauge, and a
    /// later past period in which the gauge DID have votes still pays emissions.
    function test_patched_distributionWithVotesStillPaysGauge() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        AlgebraGauge gauge = e.gauge();
        EternalVirtualPool pool = e.virtualPool();
        Kitten kitten = e.kitten();

        voter.distribute(6, address(gauge));
        uint128 rate6 = pool.rewardRate0();
        assertGt(rate6, 0, "period 6 set a positive rate");
        assertEq(pool.rewardReserve0(), EMISSIONS, "period 6 funded 1000e18");
        assertEq(kitten.balanceOf(address(pool)), EMISSIONS, "KITTEN sits in the virtual pool");
        assertEq(kitten.balanceOf(address(voter)), 0, "voter paid out period-6 emissions");

        // A missed distribution for a past period the gauge was voted for still settles.
        kitten.mint(address(voter), EMISSIONS);
        voter.setupPeriod(5, EMISSIONS, 100);
        voter.setGaugeVotes(5, address(gauge), 100);
        voter.distribute(5, address(gauge));

        assertEq(pool.rewardReserve0(), 2 * EMISSIONS, "period 5 added another 1000e18");
        assertGt(pool.rewardRate0(), 0, "rate remains positive after the missed distribution");
        assertEq(kitten.balanceOf(address(voter)), 0, "voter paid out period-5 emissions");
        assertEq(kitten.balanceOf(address(pool)), 2 * EMISSIONS, "pool holds both periods");
    }
}
