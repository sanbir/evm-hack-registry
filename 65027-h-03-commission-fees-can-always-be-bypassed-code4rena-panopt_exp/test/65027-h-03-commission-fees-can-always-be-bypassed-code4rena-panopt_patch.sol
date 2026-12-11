// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollateralTracker.settleBurn
// charges the premium fee alone when shortAmount == longAmount == 0 (the settle-premium
// path), instead of min(premiumFee, notionalFee = 0). This is the conditional Panoptic
// shipped in commit 5bff34b. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.sol";

// Patch verification for finding 65027 (Panoptic H-03, commission fees can be bypassed).
// The control (the bypass works on the original code) is the PoC's own test,
// test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt_exp.sol.
//
// Run offline: forge test --offline -vv
contract CommissionBypassPatchTest is Test {
    int256 internal constant SEED = 10_000_000;
    int128 internal constant NOTIONAL = 1_000_000;
    int128 internal constant PREMIUM = 50_000;

    /// Same attack, patched CollateralTracker: settling the premium first now charges the
    /// 10% premium fee (5000), so the exploit's check that it paid nothing reverts and the
    /// whole run is rolled back. Replaying the same two steps by hand shows the fee is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CollateralTracker ct = e.ct();
        PanopticPool pool = e.pool();

        vm.expectRevert(bytes("commission not bypassed"));
        e.run();

        // The reverted run left the position untouched and booked nothing.
        assertEq(ct.totalCommissionPaid(), 0, "reverted: nothing booked");
        assertEq(pool.pendingPremium(address(e)), PREMIUM, "premium still pending");
        assertEq(pool.positionNotional(address(e)), NOTIONAL, "position still open");

        // The same settle-then-burn sequence, executed as the exploit's own calls.
        vm.startPrank(address(e));
        pool.settlePremium(address(e));
        assertEq(ct.commissionPaidBy(address(e)), 5000, "settle-premium charges the premium fee");
        pool.burnPosition(address(e));
        vm.stopPrank();

        assertEq(ct.totalCommissionPaid(), 5000, "settle-then-burn pays 5000");
        assertEq(ct.commissionPaidBy(address(e)), 5000, "charlie paid 5000");
        // 50_000 premium + 5_000 commission left the account.
        assertEq(ct.balance(address(e)), SEED - 50_000 - 5_000, "balance debited premium + commission");
    }

    /// Both exits now cost the same commission: an honest one-step burn still pays
    /// min(premiumFee, notionalFee) = 5000, and settle-then-burn pays the same 5000.
    function test_patched_bothExitsPaySameCommission() public {
        (CollateralTracker ctA, PanopticPool poolA) = _fresh();
        address alice = address(0xA11CE);
        ctA.seed(alice, SEED);
        poolA.openPosition(alice, NOTIONAL, PREMIUM);
        poolA.burnWithPremium(alice);
        assertEq(ctA.totalCommissionPaid(), 5000, "honest burn: min(5000, 100000)");
        assertEq(ctA.balance(alice), SEED - 50_000 - 5_000, "alice debited premium + commission");

        (CollateralTracker ctB, PanopticPool poolB) = _fresh();
        address bob = address(0xB0B);
        ctB.seed(bob, SEED);
        poolB.openPosition(bob, NOTIONAL, PREMIUM);
        poolB.settlePremium(bob);
        poolB.burnPosition(bob);
        assertEq(ctB.totalCommissionPaid(), 5000, "settle then burn: same 5000");
        assertEq(ctB.balance(bob), ctA.balance(alice), "same final balance either way");
    }

    /// A burn with a premium still takes the minimum of the two fees: when the notional
    /// fee is the smaller one it is charged, not the premium fee.
    function test_patched_burnStillTakesMinOfFees() public {
        (CollateralTracker ct, PanopticPool pool) = _fresh();
        address carol = address(0xCA201);
        ct.seed(carol, SEED);
        // notional fee = 1_000 * 10 * 100 / 10_000 = 100; premium fee = 5_000
        pool.openPosition(carol, 1_000, PREMIUM);
        pool.burnWithPremium(carol);
        assertEq(ct.totalCommissionPaid(), 100, "min(5000, 100) = 100");
    }

    function _fresh() internal returns (CollateralTracker ct, PanopticPool pool) {
        ct = new CollateralTracker();
        pool = new PanopticPool(ct, 1000, 100);
        ct.setPool(address(pool));
    }
}
