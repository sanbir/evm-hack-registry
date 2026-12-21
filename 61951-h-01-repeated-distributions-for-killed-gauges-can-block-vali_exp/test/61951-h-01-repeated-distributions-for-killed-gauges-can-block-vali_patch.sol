// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): a killed gauge sets
// es.killedDistributed on the first distribute() of the period and returns early
// on a replay, as Pashov recommended. es.distributed stays false so a revived
// gauge can still be paid. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/61951-h-01-repeated-distributions-for-killed-gauges-can-block-vali.sol";

// Patch verification for finding 61951 (killed-gauge distribute() replay).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61951-h-01-repeated-distributions-for-killed-gauges-can-block-vali_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61951PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched Voter: the first killed-gauge clawback still happens,
    /// the nine replays are no-ops, so the Voter still holds the 90e18 owed to the
    /// live gauges. The exploit's require that 90e18 was drained then reverts, and
    /// the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("killed-gauge replay did not drain the Voter"));
        e.run();

        // Constructor state is restored: the minter still holds the period's 100e18,
        // the Voter was not drained, and nothing was marked at the SINK.
        assertEq(e.kitten().balanceOf(address(e.minter())), 100 ether, "minter still holds period emissions");
        assertEq(e.kitten().balanceOf(address(e.voter())), 0, "voter unfunded after rollback");
        assertEq(e.marker().balanceOf(SINK), 0, "no blocked-emissions marker");
        assertEq(e.improperlyDrained(), 0, "no drain recorded");
        assertFalse(e.validDistributionBlocked(), "valid distribution was not blocked");
    }

    /// Honest flow through the patched Voter: one killed-gauge clawback, a replay
    /// that leaves balances unchanged, a live gauge that still gets its 45e18, and
    /// a revived killed gauge that can still be paid because es.distributed stayed
    /// false.
    function test_patched_killedReplayBlockedAndLiveDistributeWorks() public {
        Exploit e = new Exploit();
        Kitten kitten = e.kitten();
        Voter voter = e.voter();
        Minter minter = e.minter();
        AlgebraGauge gaugeC = e.gaugeC();
        StandardGauge gaugeA = e.gaugeA();

        voter.distribute(address(gaugeC));
        assertEq(kitten.balanceOf(address(voter)), 90 ether, "first killed clawback leaves 90e18");
        assertEq(kitten.balanceOf(address(minter)), 10 ether, "killed share returned to minter once");

        voter.distribute(address(gaugeC));
        assertEq(kitten.balanceOf(address(voter)), 90 ether, "replay does not claw back again");
        assertEq(kitten.balanceOf(address(minter)), 10 ether, "minter still holds only the first 10e18");

        voter.distribute(address(gaugeA));
        assertEq(kitten.balanceOf(address(gaugeA)), 45 ether, "live gauge_a received its 45e18");
        assertEq(kitten.balanceOf(address(voter)), 45 ether, "voter still holds the unpaid remainder");

        // Revive the killed gauge: es.distributed is still false, so the missed
        // 10e18 can be paid to the gauge.
        voter.registerGauge(1, address(gaugeC), address(0xC0), 10, true, true);
        voter.distribute(address(gaugeC));
        assertEq(kitten.balanceOf(address(gaugeC)), 10 ether, "revived gauge_c received its 10e18");
        assertEq(kitten.balanceOf(address(voter)), 35 ether, "voter paid the revived gauge");
    }
}
