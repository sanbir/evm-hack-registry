// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched StabilityPool: enableCollateral never reuses a sunset index, and
// disableAfterExpiry retires that index without clearing per-depositor gains.
// The Exploit below is otherwise the original attack.
import "../patch/src/test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa.sol";

// Patch verification for Pashov Roots H-01 (#55111).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract OverwriteCollateralGainsPatchTest is Test {
    /// Same attack, patched pool: coll C is not written over index 0, so the
    /// attack's require that the index was reused reverts and no coll C moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StabilityPool sp = e.sp();
        MockCollateral collA = e.collA();

        assertEq(address(sp.collateralTokens(0)), address(collA), "setup: index 0 is collA");
        assertEq(sp.collateralCount(), 1, "setup: only collA");
        assertEq(collA.balanceOf(address(sp)), 0, "setup: pool holds no collA");

        vm.expectRevert(bytes("should overwrite index 0"));
        e.run();

        assertEq(address(sp.collateralTokens(0)), address(collA), "index 0 still collA");
        assertEq(sp.collateralCount(), 1, "collC was not enabled");
        assertEq(address(e.collC()), address(0), "collC deploy rolled back");
        assertEq(e.aliceCollCAfter(), 0, "alice received no collC");
        assertFalse(e.bobClaimFailed(), "harm path did not run");
        assertEq(collA.balanceOf(address(sp)), 0, "pool was not left holding a drained distribution");
        assertEq(sp.collateralGainsByDepositor(address(e.alice()), 0), 0, "no leftover gain booked");
    }

    /// Sunset coll A can be retired in place. A later collateral takes the next
    /// index, old gains pay coll A, and a new distribution splits in coll C.
    function test_patched_freshIndexPaysOldToken() public {
        StabilityPool sp = new StabilityPool();
        MockCollateral collA = new MockCollateral("Collateral A", "CA");
        MockCollateral collC = new MockCollateral("Collateral C", "CC");
        Actor alice = new Actor();
        Actor bob = new Actor();

        assertEq(sp.enableCollateral(collA), 0, "collA at 0");
        alice.provide(sp, 100e18);
        bob.provide(sp, 100e18);
        sp.offsetAndDistribute(0, 100e18);
        alice.withdraw0(sp);
        assertEq(sp.collateralGainsByDepositor(address(alice), 0), 50e18, "alice accrued 50 collA");

        sp.startCollateralSunset(0);
        sp.disableAfterExpiry(0);
        assertTrue(sp.collateralDisabled(0), "index 0 retired");
        assertEq(address(sp.collateralTokens(0)), address(collA), "disable does not reassign");
        assertEq(sp.collateralGainsByDepositor(address(alice), 0), 50e18, "pending gain kept");
        assertEq(sp.epochToScaleToSums(0, 0, 0), 100e18, "product sum kept");

        vm.expectRevert(bytes("already disabled"));
        sp.disableAfterExpiry(0);
        vm.expectRevert(bytes("collateral disabled"));
        sp.offsetAndDistribute(0, 1);

        uint256 idxC = sp.enableCollateral(collC);
        assertEq(idxC, 1, "collC gets a fresh index");
        assertEq(address(sp.collateralTokens(0)), address(collA), "index 0 still collA");
        assertEq(sp.collateralCount(), 2, "two slots");

        alice.claim(sp, address(alice), 0);
        bob.claim(sp, address(bob), 0);
        assertEq(collA.balanceOf(address(alice)), 50e18, "alice paid in collA");
        assertEq(collA.balanceOf(address(bob)), 50e18, "bob paid in collA");
        assertEq(collC.balanceOf(address(alice)), 0, "alice got no collC from index 0");
        assertEq(collA.balanceOf(address(sp)), 0, "collA pool cleared by the real claims");

        sp.offsetAndDistribute(1, 50e18);
        alice.claim(sp, address(alice), 1);
        bob.claim(sp, address(bob), 1);
        assertEq(collC.balanceOf(address(alice)), 25e18, "alice collC share");
        assertEq(collC.balanceOf(address(bob)), 25e18, "bob collC share");
        assertEq(collC.balanceOf(address(sp)), 0, "collC fully claimed");
    }
}
