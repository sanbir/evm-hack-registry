// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.repayOnBehalf
// requires a third-party repayment to cover at least 1% of the borrower's debt (the
// minimum Regnum Aurum shipped for H-21) and credits the repaid amount against the
// capitalized debt. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol";

// Patch verification for finding 66183 (dust repayOnBehalf capitalizes interest).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_exp.sol.
//
// Run: cd 66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_exp && forge test --offline -vv
contract Finding66183PatchTest is Test {
    uint256 constant RAY = 1e27;

    /// Same attack, patched pool: the 1-wei repayOnBehalf reverts, Alice's principal
    /// stays 1000 and the same index path bills her the fair 1200.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        Token asset = e.asset();
        address alice = address(e.alice());

        vm.expectRevert(bytes("min repay"));
        e.run();

        // The dust repay did not touch the position.
        assertEq(pool.rawBalance(alice), 1000 ether, "raw principal stays 1000");
        assertEq(pool.positionIndex(alice), RAY, "position index stays 1.0");
        assertEq(asset.balanceOf(address(e)), 1, "attacker keeps its 1 wei");

        // The same index path as the attack: 1.0 -> 1.1 -> 1.2.
        pool.accrue(11 * 1e26);
        pool.accrue(12 * 1e26);
        assertEq(pool.debtOf(alice), 1200 ether, "Alice owes the fair 1200, not 1210");

        e.alice().repayAll(pool, asset);
        assertEq(pool.rawBalance(alice), 0, "position closed");
        assertEq(asset.balanceOf(address(pool)), 1200 ether, "pool takes exactly 1200");
        assertEq(asset.balanceOf(alice), 10 ether, "Alice keeps the 10 RA the attack would have taken");
    }

    /// An honest third-party repayment of at least 1% still works and reduces the debt
    /// by exactly the amount paid; the borrower then closes the position.
    function test_patched_thirdPartyRepayReducesDebt() public {
        Token asset = new Token("RA");
        LendingPool pool = new LendingPool(asset);
        Borrower alice = new Borrower();
        asset.mint(address(pool), 1000 ether);
        pool.borrow(address(alice), 1000 ether);
        pool.accrue(11 * 1e26);
        assertEq(pool.debtOf(address(alice)), 1100 ether, "debt 1100 at index 1.1");

        address helper = makeAddr("helper");
        asset.mint(helper, 100 ether);
        vm.startPrank(helper);
        asset.approve(address(pool), 100 ether);
        pool.repayOnBehalf(address(alice), 100 ether);
        vm.stopPrank();

        assertEq(pool.debtOf(address(alice)), 1000 ether, "debt falls by the 100 repaid");
        assertEq(pool.rawBalance(address(alice)), 1000 ether, "principal 1100 - 100");
        assertEq(asset.balanceOf(address(pool)), 100 ether, "pool received the 100");

        pool.accrue(12 * 1e26);
        uint256 due = pool.debtOf(address(alice));
        asset.mint(address(alice), due - asset.balanceOf(address(alice)));
        alice.repayAll(pool, asset);
        assertEq(pool.rawBalance(address(alice)), 0, "position closed");
        assertEq(asset.balanceOf(address(pool)), 100 ether + due, "pool received the full repayment");
    }

    /// A third-party repayment below 1% of the debt is rejected; the borrower can
    /// still repay any amount of their own debt through repayOnBehalf.
    function test_patched_minimumAppliesOnlyToThirdParties() public {
        Token asset = new Token("RA");
        LendingPool pool = new LendingPool(asset);
        asset.mint(address(pool), 1000 ether);
        pool.borrow(address(this), 1000 ether);
        pool.accrue(11 * 1e26);

        address helper = makeAddr("helper");
        asset.mint(helper, 11 ether);
        vm.startPrank(helper);
        asset.approve(address(pool), 11 ether);
        vm.expectRevert(bytes("min repay"));
        pool.repayOnBehalf(address(this), 11 ether - 1); // just under 1% of 1100
        pool.repayOnBehalf(address(this), 11 ether); // exactly 1% is accepted
        vm.stopPrank();
        assertEq(pool.debtOf(address(this)), 1089 ether, "1100 - 11");

        asset.approve(address(pool), 1 ether);
        pool.repayOnBehalf(address(this), 1 ether); // the borrower may repay a small amount
        assertEq(pool.debtOf(address(this)), 1088 ether, "1089 - 1");
    }
}
