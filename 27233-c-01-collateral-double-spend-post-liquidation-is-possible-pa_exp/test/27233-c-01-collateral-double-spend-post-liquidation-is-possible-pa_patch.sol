// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AssetManager's Seize
// branch also subtracts `amount` from the borrower's depositAmount, the one-liner
// Lumin shipped for Pashov C-01. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/27233-c-01-collateral-double-spend-post-liquidation-is-possible-pa.sol";

// Patch verification for finding 27233 (Seize forgets to decrement depositAmount).
// The control (the double-spend happens on the original code) is the PoC's own test,
// test/27233-c-01-collateral-double-spend-post-liquidation-is-possible-pa_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract LuminCollateralDoubleSpendPatchTest is Test {
    /// Same run, patched AssetManager: Seize zeroes Bob's depositAmount, so the
    /// exploit's check that it is still 500 reverts and nobody is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        AssetManager am = e.am();

        assertEq(token.balanceOf(address(am)), 0);
        assertEq(token.balanceOf(address(e.bob())), 0);
        assertEq(token.balanceOf(address(e.carol())), 0);

        vm.expectRevert(bytes("bob deposit wrongly decremented - bug not present"));
        e.run();

        // The run was rolled back: Bob took nothing, Carol has no shortfall.
        assertEq(e.bobRecoveredAfterSeize(), 0, "bob recovered nothing");
        assertEq(token.balanceOf(address(e.bob())), 0, "bob balance unchanged");
        assertEq(token.balanceOf(address(e.alice())), 0, "alice balance unchanged");
        assertEq(token.balanceOf(address(e.carol())), 0, "carol balance unchanged");
        assertEq(token.balanceOf(address(am)), 0, "pool unchanged");
        (uint256 carolDep, uint256 carolLocked) = am.depositOf(address(e.carol()));
        assertEq(carolDep, 0, "carol claim unchanged");
        assertEq(carolLocked, 0);
        (uint256 bobDep, uint256 bobLocked) = am.depositOf(address(e.bob()));
        assertEq(bobDep, 0, "bob deposit unchanged");
        assertEq(bobLocked, 0);
        console2.log("patched run reverted; pool");
        console2.log(token.balanceOf(address(am)));
        console2.log("bob recovered");
        console2.log(e.bobRecoveredAfterSeize());
    }

    /// Honest Seize: the lender is credited `amount`, the borrower keeps only
    /// the unlocked remainder, and the other depositor can withdraw in full.
    function test_patched_liquidationPaysLenderAndLeavesDepositorWhole() public {
        MockToken token = new MockToken();
        AssetManager am = new AssetManager(token);
        Depositor carol = new Depositor(token, am);
        Depositor bob = new Depositor(token, am);
        Depositor alice = new Depositor(token, am);

        // The attack's amounts: Carol 1000, Bob locks all 500, Seize pays Alice 500.
        carol.deposit(1000);
        bob.deposit(500);
        bob.lock(500);
        am.liquidate(address(bob), address(alice), 500);

        (uint256 bobDep, uint256 bobLocked) = am.depositOf(address(bob));
        assertEq(bobLocked, 0, "lock released");
        assertEq(bobDep, 0, "seized deposit left the borrower");
        (uint256 aliceDep, uint256 aliceLocked) = am.depositOf(address(alice));
        assertEq(aliceDep, 500, "lender credited the seized amount");
        assertEq(aliceLocked, 0);
        (uint256 carolDep,) = am.depositOf(address(carol));
        assertEq(carolDep, 1000, "carol claim unchanged");
        assertEq(token.balanceOf(address(am)), 1500, "pool still holds both deposits");

        vm.expectRevert(bytes("insufficient free balance"));
        bob.withdraw(500);
        assertEq(token.balanceOf(address(bob)), 0, "bob took nothing");

        alice.withdraw(500);
        assertEq(token.balanceOf(address(alice)), 500);
        assertEq(token.balanceOf(address(am)), 1000, "pool holds carol");
        carol.withdraw(1000);
        assertEq(token.balanceOf(address(carol)), 1000);
        assertEq(token.balanceOf(address(am)), 0, "pool empty after honest withdrawals");
        (uint256 carolAfter,) = am.depositOf(address(carol));
        assertEq(carolAfter, 0);

        // A partial seize subtracts only `amount`: Bob keeps the unlocked remainder.
        MockToken token2 = new MockToken();
        AssetManager am2 = new AssetManager(token2);
        Depositor carol2 = new Depositor(token2, am2);
        Depositor bob2 = new Depositor(token2, am2);
        Depositor alice2 = new Depositor(token2, am2);

        carol2.deposit(1000);
        bob2.deposit(500);
        bob2.lock(200);
        am2.liquidate(address(bob2), address(alice2), 200);

        (uint256 bobDep2, uint256 bobLocked2) = am2.depositOf(address(bob2));
        assertEq(bobDep2, 300, "remainder stays");
        assertEq(bobLocked2, 0);
        (uint256 aliceDep2,) = am2.depositOf(address(alice2));
        assertEq(aliceDep2, 200, "lender credited 200");

        vm.expectRevert(bytes("insufficient free balance"));
        bob2.withdraw(301);
        bob2.withdraw(300);
        alice2.withdraw(200);
        carol2.withdraw(1000);
        assertEq(token2.balanceOf(address(bob2)), 300);
        assertEq(token2.balanceOf(address(alice2)), 200);
        assertEq(token2.balanceOf(address(carol2)), 1000);
        assertEq(token2.balanceOf(address(am2)), 0);

        console2.log("full seize bob deposit");
        console2.log(bobDep);
        console2.log("full seize alice credit");
        console2.log(aliceDep);
        console2.log("partial remainder");
        console2.log(bobDep2);
    }
}
