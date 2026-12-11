// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pawn.pawn() enforces a maximum
// 80% loan-to-value on the collateral value, and Pawn.liquidate() also opens during the term
// once the debt exceeds 85% of the collateral value (Shieldify's recommendations A and B).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle.sol";

// Patch verification for finding 64681 (Shiny Pawn: no on-chain LTV check, time-only liquidation).
// The control (the bad debt appears on the original code) is the PoC's own test,
// test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle_exp.sol.
//
// Run offline: forge test --offline -vv
contract PawnPatchTest is Test {
    /// Same run, patched Pawn: the 1,800 offer against a 2,000 valuation (90% LTV) is rejected
    /// at origination, so no position exists and no bad debt can build up.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Pawn pawnContract = exploit.pawnContract();

        vm.expectRevert(bytes("LTV too high"));
        exploit.run();

        assertEq(pawnContract.nextId(), 0, "no position opened");
        (uint256 offer, uint256 collateralValue, uint256 deadline, bool active) = pawnContract.positions(0);
        assertEq(offer, 0, "no principal lent");
        assertEq(collateralValue, 0, "no collateral booked");
        assertEq(deadline, 0, "no deadline");
        assertFalse(active, "position inactive");
        assertEq(pawnContract.badDebt(0), 0, "no bad debt");
        assertEq(exploit.badDebt(), 0, "exploit recorded no bad debt");
        assertFalse(exploit.earlyLiquidationBlocked(), "run rolled back");
    }

    /// An honest loan inside the cap still originates; while it is healthy it can only be
    /// liquidated at the deadline, exactly as before.
    function test_patched_conservativeLoanStillWorks() public {
        Pawn pawnContract = new Pawn();

        // 1,600 against 2,000 is exactly the 80% cap.
        uint256 id = pawnContract.pawn(2_000, 1_600, 1_000);
        assertEq(id, 0, "first id");
        (uint256 offer, uint256 collateralValue, uint256 deadline, bool active) = pawnContract.positions(id);
        assertEq(offer, 1_600, "principal");
        assertEq(collateralValue, 2_000, "collateral");
        assertEq(deadline, 1_000, "deadline");
        assertTrue(active, "active");

        // Healthy (1,600 <= 85% of 2,000 = 1,700): no early liquidation.
        vm.expectRevert(bytes("healthy"));
        pawnContract.liquidate(id, 500);

        // At the deadline the time-based path still works.
        pawnContract.liquidate(id, 1_000);
        (,,, active) = pawnContract.positions(id);
        assertFalse(active, "liquidated at deadline");
        assertEq(pawnContract.badDebt(id), 0, "no bad debt");
    }

    /// The new health-factor path: when the collateral value falls during the term so that the
    /// debt exceeds 85% of it, the position can be liquidated before the deadline, while the
    /// collateral still covers the principal.
    function test_patched_unhealthyLoanLiquidatableBeforeDeadline() public {
        Pawn pawnContract = new Pawn();
        uint256 id = pawnContract.pawn(2_000, 1_600, 1_000);

        // 1,800 * 85% = 1,530 < 1,600 debt: unhealthy, but still fully collateralized.
        pawnContract.updateCollateralValue(id, 1_800);
        assertEq(pawnContract.badDebt(id), 0, "still covered");

        pawnContract.liquidate(id, 500);
        (,,, bool active) = pawnContract.positions(id);
        assertFalse(active, "liquidated during the term");
        assertEq(pawnContract.badDebt(id), 0, "recovered before any bad debt");

        // A second liquidation of the same position is refused.
        vm.expectRevert(bytes("inactive"));
        pawnContract.liquidate(id, 600);
    }
}
