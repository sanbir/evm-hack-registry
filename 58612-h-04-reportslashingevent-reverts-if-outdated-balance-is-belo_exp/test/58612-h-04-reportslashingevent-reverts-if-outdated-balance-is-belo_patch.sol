// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): reportSlashingEvent no
// longer compares the slash with the stale stored val.balance and records it in
// totalSlashing / validatorSlashing, the way Kinetiq's shipped ValidatorManager does.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo.sol";

// Patch verification for finding 58612 (Kinetiq H-04). The control (the hourly
// generatePerformance update reverts on the original code) is the PoC's own test,
// test/58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo_exp.sol.
//
// Run: forge test --offline -vv
contract Finding58612PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant valA = address(0xA11CE);
    address internal constant valB = address(0xB0B);

    /// Same run, patched ValidatorManager: generatePerformance no longer reverts, so the
    /// Exploit's own check that the update was bricked fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarkerToken marker = e.marker();
        ValidatorManager vm_ = e.vuln();

        vm.expectRevert(bytes("no DoS: generatePerformance did not revert"));
        e.run();

        // No unrecordable slash surfaced at the sink, no DoS recorded.
        assertEq(marker.balanceOf(SINK), 0, "no harm marked at sink");
        assertFalse(e.performanceReverted(), "no DoS recorded");
        assertEq(vm_.totalSlashing(), 0, "run rolled back");
    }

    /// Replays the Exploit's setup step by step (it is the operator of its own
    /// OracleManager, so the update is driven from here through a copy of the setup):
    /// the same 110e18 slash against a stale 100e18 stored balance is now recorded and
    /// the hourly update completes for every validator.
    function test_patched_generatePerformanceRecordsSlash() public {
        ValidatorManager vmgr = new ValidatorManager();
        OracleManager oracle = new OracleManager(address(vmgr));
        vmgr.setOracleManager(address(oracle));
        vmgr.addValidator(valA, 100e18); // stale stored balance (real one grew to 500e18)
        vmgr.addValidator(valB, 200e18);

        oracle.seedReport(valA, 110e18, 0); // averaged slash 110e18 > stale 100e18
        oracle.seedReport(valB, 5e18, 0); // valB slashed too: the loop must reach it

        assertTrue(oracle.generatePerformance(), "hourly update completes");
        emit log_named_uint("valA slash recorded", vmgr.validatorSlashing(valA));
        emit log_named_uint("totalSlashing", vmgr.totalSlashing());

        assertEq(vmgr.validatorSlashing(valA), 110e18, "valA slash recorded");
        assertEq(vmgr.validatorSlashing(valB), 5e18, "valB slash recorded");
        assertEq(vmgr.totalSlashing(), 115e18, "total slashing");

        // Next round: the oracle's cumulative slash for valA rises to 150e18 with 110e18
        // already accounted; only the 40e18 increment is reported.
        oracle.seedReport(valA, 150e18, 110e18);
        oracle.seedReport(valB, 5e18, 5e18);
        assertTrue(oracle.generatePerformance(), "second update completes");
        assertEq(vmgr.validatorSlashing(valA), 150e18, "valA cumulative slash");
        assertEq(vmgr.totalSlashing(), 155e18, "total slashing after round 2");
    }

    /// The remaining guards still hold: zero slashes, unknown validators and callers
    /// other than the oracle manager are rejected.
    function test_patched_guardsStillHold() public {
        ValidatorManager vmgr = new ValidatorManager();
        vmgr.setOracleManager(address(this));
        vmgr.addValidator(valA, 100e18);

        vm.expectRevert(bytes("Invalid slash amount"));
        vmgr.reportSlashingEvent(valA, 0);

        vm.expectRevert(bytes("EnumerableMap: nonexistent key"));
        vmgr.reportSlashingEvent(address(0xDEAD), 1e18);

        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("Caller is not oracle manager"));
        vmgr.reportSlashingEvent(valA, 1e18);

        vmgr.reportSlashingEvent(valA, 1e18);
        assertEq(vmgr.validatorSlashing(valA), 1e18, "slash recorded");
    }
}
