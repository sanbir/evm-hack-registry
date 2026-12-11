// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValidatorManager.deactivateValidator
// zeroes validatorData.balance after it creates the rebalance withdrawal request, as Pashov's
// H-03 recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/58611-h-03-deactivated-validator-retains-old-balance-after-reactiv.sol";

// Patch verification for Kinetiq finding 58611 (H-03: deactivated validator retains its old
// balance after reactivation). The control (the oracle update underflows on the original code)
// is the PoC's own test, test/58611-h-03-deactivated-validator-retains-old-balance-after-reactiv_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58611PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant valA = address(0xA11CE);
    address internal constant valB = address(0xB0B);

    /// Same run, patched manager: deactivateValidator no longer leaves the stale 100e18 behind,
    /// so the exploit's own check that the balance is stale fails and the run is rolled back.
    /// Replaying the same six steps on the same manager, the oracle update for the reactivated
    /// validator succeeds instead of underflowing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ValidatorManager mgr = e.vuln();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("balance should be stale after deactivation"));
        e.run();

        // Nothing recorded: no DoS flag, nothing marked at the sink, manager state rolled back.
        assertFalse(e.updateReverted(), "no DoS recorded");
        assertEq(marker.balanceOf(SINK), 0, "nothing marked at the sink");
        assertEq(mgr.totalBalance(), 0, "run rolled back");

        // The same sequence the exploit drives, step by step (the Exploit holds ORACLE_ROLE).
        vm.startPrank(address(e));
        mgr.addValidator(valA, 100e18);
        mgr.addValidator(valB, 200e18);
        mgr.deactivateValidator(valA);
        assertEq(mgr.balanceOfValidator(valA), 0, "deactivation zeroes the stored balance");
        assertEq(mgr.totalBalance(), 300e18, "stake still counted until the withdrawal settles");
        mgr.settleRebalanceWithdrawal(valA);
        assertEq(mgr.totalBalance(), 200e18, "withdrawn 100e18 left the system");
        mgr.updateValidatorPerformance(valB, 40e18);
        assertEq(mgr.totalBalance(), 40e18, "valB slashed to 40e18");
        mgr.reactivateValidator(valA);
        // The step that underflowed on the original code (40 - 100 + 0) now computes 40 - 0 + 0.
        mgr.updateValidatorPerformance(valA, 0);
        vm.stopPrank();

        assertEq(mgr.totalBalance(), 40e18, "totalBalance = valA 0 + valB 40");
        assertEq(mgr.balanceOfValidator(valA), 0, "valA balance");
        assertTrue(mgr.isActive(valA), "valA active again");
        emit log_named_uint("totalBalance after the reactivated validator's update", mgr.totalBalance());
    }

    /// Honest lifecycle on the patched manager: a validator is deactivated, its withdrawal
    /// settles, it is reactivated and re-funded, and totalBalance always equals the stored
    /// validator balances plus the pending withdrawal.
    function test_patched_deactivateReactivateKeepsAccounting() public {
        ValidatorManager m = new ValidatorManager(); // this test holds ORACLE_ROLE
        m.addValidator(valA, 100e18);
        m.addValidator(valB, 200e18);

        // Active validators update as before.
        m.updateValidatorPerformance(valB, 220e18);
        assertEq(m.totalBalance(), 320e18, "100 + 220");

        m.deactivateValidator(valA);
        assertFalse(m.isActive(valA), "valA inactive");
        assertEq(m.balanceOfValidator(valA), 0, "stored balance zeroed");
        assertEq(m.totalBalance(), 320e18, "220 stored + 100 pending withdrawal");

        // Still guarded: no reactivation while the withdrawal is pending, no double deactivation.
        vm.expectRevert(bytes("Validator has pending rebalance"));
        m.reactivateValidator(valA);
        vm.expectRevert(bytes("Validator already inactive"));
        m.deactivateValidator(valA);

        m.settleRebalanceWithdrawal(valA);
        assertEq(m.totalBalance(), 220e18, "withdrawal left the system");

        m.reactivateValidator(valA);
        assertTrue(m.isActive(valA), "valA active again");

        // valA is re-funded with 50e18 and reported by the oracle: counted once, from zero.
        m.updateValidatorPerformance(valA, 50e18);
        assertEq(m.balanceOfValidator(valA), 50e18, "valA reported");
        assertEq(m.totalBalance(), 270e18, "220 + 50");
        assertEq(m.totalBalance(), m.balanceOfValidator(valA) + m.balanceOfValidator(valB), "sum of validators");

        // A validator with no stake deactivates without a withdrawal and reactivates at once.
        address valC = address(0xC0C);
        m.addValidator(valC, 0);
        m.deactivateValidator(valC);
        m.reactivateValidator(valC);
        m.updateValidatorPerformance(valC, 10e18);
        assertEq(m.totalBalance(), 280e18, "270 + 10");
    }
}
