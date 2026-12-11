// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.repayOnBehalf
// requires a third-party repayment to cover at least 1% of the position's debt, the
// minimum Regnum Aurum added, and credits the repayment to the position. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol";

// Patch verification for finding 66362 (dust repayOnBehalf capitalizes interest).
// The control (Alice ends up owing 1210 on the original code) is the PoC's own test,
// test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66362PatchTest is Test {
    /// Same run, patched pool: the 1-wei repayOnBehalf reverts, so Alice's principal is
    /// never capitalized and her debt at index 1.2 is the fair 1200.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        Token asset = e.asset();
        Borrower alice = e.alice();

        vm.expectRevert(bytes("min repay"));
        e.run();

        // The run was rolled back: the position is untouched.
        assertEq(pool.rawBalance(address(alice)), 1000 ether, "raw principal stays 1000");
        assertEq(pool.positionIndex(address(alice)), 1e27, "position index stays 1.0");
        assertEq(pool.usageIndex(), 1e27, "index rolled back too");
        assertEq(asset.balanceOf(address(e)), 1, "attacker keeps its 1 wei");

        // The same index path without the forced capitalization: Alice owes the fair 1200.
        pool.accrue(11 * 1e26);
        pool.accrue(12 * 1e26);
        uint256 due = pool.debtOf(address(alice));
        assertEq(due, 1200 ether, "fair debt 1200, not 1210");
        alice.repayAll(pool, asset);
        assertEq(pool.rawBalance(address(alice)), 0, "closed");
        assertEq(asset.balanceOf(address(pool)), 1200 ether, "pool takes exactly 1200");
        assertEq(asset.balanceOf(address(alice)), 10 ether, "alice keeps 10 of her 210");
        console2.log("patched debt at index 1.2");
        console2.log(due);
    }

    /// repayOnBehalf still works for honest payers: a third party paying at least 1% of
    /// the debt reduces it by exactly the amount paid, a smaller third-party payment is
    /// rejected, the borrower may repay any amount, and the position closes normally.
    function test_patched_repayOnBehalfStillWorks() public {
        Token asset = new Token("RA");
        LendingPool pool = new LendingPool(asset);
        asset.mint(address(pool), 1000 ether);
        pool.borrow(address(this), 1000 ether);
        pool.accrue(11 * 1e26);
        assertEq(pool.debtOf(address(this)), 1100 ether, "debt 1100 at index 1.1");

        address friend = address(0xF00D);
        asset.mint(friend, 200 ether);
        vm.startPrank(friend);
        asset.approve(address(pool), type(uint256).max);

        // Below 1% of 1100 (11 RA): rejected, nothing changes.
        vm.expectRevert(bytes("min repay"));
        pool.repayOnBehalf(address(this), 10 ether);
        assertEq(pool.rawBalance(address(this)), 1000 ether, "small third-party repay rejected");

        // 110 RA (10%): accepted and credited in full.
        pool.repayOnBehalf(address(this), 110 ether);
        vm.stopPrank();
        assertEq(pool.debtOf(address(this)), 990 ether, "1100 - 110");
        assertEq(asset.balanceOf(friend), 90 ether, "friend paid 110");

        // The borrower itself is not bound by the minimum.
        asset.approve(address(pool), type(uint256).max);
        pool.repayOnBehalf(address(this), 1 ether);
        assertEq(pool.debtOf(address(this)), 989 ether, "self repay of 1 credited");

        // The position closes through repay() as before.
        asset.mint(address(this), 100 ether); // 1000 borrowed - 1 repaid + top-up
        pool.repay(pool.debtOf(address(this)));
        assertEq(pool.rawBalance(address(this)), 0, "closed");
        assertEq(asset.balanceOf(address(pool)), 1100 ether, "pool received 110 + 1 + 989");
    }
}
