// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DebtToken tracks the borrowed
// amounts (scaled by the usage index) in a separate scaledPrincipalSupply and totalSupply
// multiplies only that by the index, as the Pashov recommendation for H-03 asks. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.sol";

// Patch verification for finding 66165 (DebtToken total supply counts minted interest twice).
// The control (the inflation happens on the original code) is the PoC's own test,
// test/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66165PatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    /// Same run, patched DebtToken: after the 100 borrow, the index doubling and the 50 borrow,
    /// the view supply is the true 250, not 450. The run's check that it got the inflated 450
    /// fails with "supply" and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        DebtToken debt = e.debt();

        vm.expectRevert(bytes("supply"));
        e.run();

        // Rolled back: nothing recorded as inflated or blocked.
        assertEq(e.inflated(), 0, "no inflated read stored");
        assertFalse(e.bobBlocked(), "bob not recorded as blocked");
        assertEq(debt.totalSupply(), 0, "no debt");

        // The same sequence on the patched token: the view equals true debt and Bob's
        // 40 borrow fits under the 300 cap.
        assertTrue(pool.borrow(ALICE, 100 ether), "first");
        pool.accrue();
        assertTrue(pool.borrow(ALICE, 50 ether), "second");
        assertEq(pool.actualDebt(), 250 ether, "true debt");
        assertEq(debt.totalSupply(), 250 ether, "view supply = true debt, not 450");
        console2.log("patched view supply after the 50 borrow", debt.totalSupply());

        assertTrue(pool.borrow(BOB, 40 ether), "bob's 40 borrow is accepted");
        assertEq(pool.actualDebt(), 290 ether, "true debt after bob");
        assertEq(debt.totalSupply(), 290 ether, "view supply after bob");
        console2.log("patched view supply after bob's 40 borrow", debt.totalSupply());
    }

    /// The patched token still does its job: totalSupply follows true debt across several
    /// borrowers, borrows at different indexes and repeated accruals, the 300 cap is still
    /// enforced, and a borrower's own balance still records the minted interest.
    function test_patched_supplyTracksTrueDebtAndCapStillHolds() public {
        LendingPool pool = new LendingPool();
        DebtToken debt = new DebtToken(pool);
        pool.bind(debt);

        assertTrue(pool.borrow(ALICE, 30 ether), "alice 30 at index 1");
        pool.accrue(); // index 2
        assertTrue(pool.borrow(BOB, 20 ether), "bob 20 at index 2");
        assertTrue(pool.borrow(ALICE, 10 ether), "alice 10 at index 2");
        assertEq(debt.totalSupply(), pool.actualDebt(), "supply = true debt at index 2");
        assertEq(debt.totalSupply(), 90 ether, "30*2 + 20 + 10");

        pool.accrue(); // index 4
        assertEq(debt.totalSupply(), 180 ether, "doubles with the index");
        assertEq(debt.totalSupply(), pool.actualDebt(), "supply = true debt at index 4");

        assertTrue(pool.borrow(BOB, 120 ether), "exactly up to the cap");
        assertEq(debt.totalSupply(), 300 ether, "at the cap");
        assertFalse(pool.borrow(BOB, 1 ether), "the cap still rejects a borrow over 300");
        assertEq(debt.totalSupply(), pool.actualDebt(), "rejected borrow changes nothing");

        // Alice's second mint still credits her the interest on her first 30 (unchanged
        // per-user accounting): scaled 30 + rayMul increase 30 + new scaled 5.
        assertEq(debt.scaledBalance(ALICE), 65 ether, "alice's own balance includes the interest");
        assertEq(debt.scaledPrincipalSupply(), 30 ether + 10 ether + 5 ether + 30 ether, "principal only");
    }
}
