// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DebtToken keeps the scaled
// borrowed principal in its own counter (`_scaledPrincipalSupply`) and totalSupply()
// scales only that by the usage index, as Pashov's recommendation asks. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.sol";

// Patch verification for finding 66344 (Regnum Aurum H-03, DebtToken total supply inflated).
// The control (the inflated supply denies a borrow that fits) is the PoC's own test,
// test/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66344PatchTest is Test {
    /// Same run, patched DebtToken: after the index doubles and 100 more is borrowed,
    /// totalSupply() reports the real 2100, so the run's check that it reads the inflated
    /// 4100 reverts. Replaying the same steps, the 400 borrow that fits the cap goes through.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DebtToken debt = e.debt();
        LendingPool pool = e.pool();
        assertEq(debt.totalSupply(), 1000 ether, "setup: 1000 borrowed at index 1");

        vm.expectRevert(bytes("reported supply"));
        e.run();

        // Rolled back: index 1.0, 1000 of debt, reported as 1000.
        assertEq(pool.index(), 1e27, "index unchanged");
        assertEq(pool.realDebt(), 1000 ether, "real debt unchanged");
        assertEq(debt.totalSupply(), 1000 ether, "reported unchanged");

        // The same state the run builds: index 1 -> 2, then 100 more.
        pool.accrue(2e27);
        pool.borrow(address(e), 100 ether);
        uint256 reported = debt.totalSupply();
        console2.log("patched reported supply", reported / 1 ether);
        console2.log("real debt", pool.realDebt() / 1 ether);
        assertEq(reported, 2100 ether, "reported equals real debt");
        assertEq(pool.realDebt(), 2100 ether, "real debt");

        // The harm is gone: 2100 + 400 = 2500 fits the cap and the borrow is allowed.
        assertTrue(pool.canBorrow(400 ether), "400 fits");
        pool.borrow(address(e), 400 ether);
        assertEq(debt.totalSupply(), 2500 ether, "at the cap");
        assertEq(pool.realDebt(), 2500 ether, "real debt at the cap");
    }

    /// The cap still binds on real debt: supply follows principal plus index growth for
    /// several borrowers and accruals, and a borrow past the cap still reverts.
    function test_patched_supplyTracksRealDebtAndCapStillBinds() public {
        DebtToken d = new DebtToken();
        LendingPool p = new LendingPool(d);
        d.setLendingPool(address(p));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        p.borrow(alice, 600 ether); // index 1.0
        assertEq(d.totalSupply(), 600 ether, "alice principal");

        p.accrue(1.5e27); // 600 -> 900
        p.borrow(bob, 300 ether); // scaled 200
        assertEq(d.totalSupply(), 1200 ether, "900 + 300");
        assertEq(p.realDebt(), 1200 ether, "real 1200");

        p.accrue(2e27); // 1200 -> 1600
        p.borrow(alice, 200 ether); // scaled 100; alice's interest is not added to the supply
        assertEq(d.totalSupply(), 1800 ether, "1600 + 200");
        assertEq(p.realDebt(), 1800 ether, "real 1800");

        // Cap 2500: 700 fits exactly, 701 does not.
        assertTrue(p.canBorrow(700 ether), "700 fits");
        assertFalse(p.canBorrow(701 ether), "701 does not");
        vm.expectRevert(LendingPool.SupplyCapExceeded.selector);
        p.borrow(bob, 701 ether);
        p.borrow(bob, 700 ether);
        assertEq(d.totalSupply(), 2500 ether, "at the cap");
        assertEq(p.realDebt(), 2500 ether, "real at the cap");
    }
}
