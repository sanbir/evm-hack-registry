// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.closeLiquidation
// only enforces the grace deadline while the position still owes debt, as Pashov's H-24
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/66186-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov.sol";

// Patch verification for finding 66186 (Regnum Aurum H-24, unclosed liquidation).
// The control (the repaid position stays stuck on the original code) is the PoC's own test,
// test/66186-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66186PatchTest is Test {
    uint256 internal constant GRACE_SLOT = 1; // LendingPool.liquidationGracePeriod
    uint256 internal constant POSITIONS_SLOT = 2; // LendingPool.positions

    function _setDebt(LendingPool pool, address who, uint256 debt) internal {
        // Position.rawDebtBalance is the first field of the struct.
        vm.store(address(pool), keccak256(abi.encode(who, POSITIONS_SLOT)), bytes32(debt));
    }

    function _post(Exploit e, uint256 amount) internal {
        ERC20 c = e.collateral();
        c.mint(address(this), amount);
        c.approve(address(e.pool()), amount);
        e.pool().openExpired(address(e.user()), amount);
    }

    /// Same run, patched pool: the repaid position closes after the deadline, so the
    /// exploit's "close must revert" check fails with "closed" and the run is rolled back.
    /// The same expired, zero-debt position then closes and the borrower withdraws all 80.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        ERC20 c = e.collateral();
        User user = e.user();

        vm.expectRevert(bytes("closed"));
        e.run();
        assertFalse(e.closeReverted(), "close did not revert");
        assertEq(c.balanceOf(address(pool)), 0, "run rolled back");

        // The exact state run() builds: 80 posted, insured, debt 0, deadline already passed.
        _post(e, 80 ether);
        assertEq(pool.debtOf(address(user)), 0, "debt");
        assertTrue(block.timestamp > pool.liquidationGracePeriod(), "deadline passed");

        user.close(pool);
        assertFalse(pool.underLiquidation(address(user)), "flag cleared");
        user.withdraw(pool);
        assertEq(c.balanceOf(address(user)), 80 ether, "borrower recovers the 80");
        assertEq(c.balanceOf(address(pool)), 0, "nothing stuck in the pool");
        assertEq(pool.collateralOf(address(user)), 0, "position emptied");
        console2.log("collateral returned to the borrower");
        console2.log(c.balanceOf(address(user)));
    }

    /// The deadline still binds an unpaid position: with debt outstanding after the grace
    /// period, closeLiquidation reverts GracePeriodExpired and the collateral stays locked.
    function test_patched_unpaidPositionStillHeldToDeadline() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        User user = e.user();
        _post(e, 80 ether);
        _setDebt(pool, address(user), 50 ether);
        assertEq(pool.debtOf(address(user)), 50 ether, "debt set");

        vm.expectRevert(bytes("GracePeriodExpired"));
        user.close(pool);
        vm.expectRevert(bytes("CannotWithdrawUnderLiquidation"));
        user.withdraw(pool);
        assertTrue(pool.underLiquidation(address(user)), "still under liquidation");
        assertEq(e.collateral().balanceOf(address(pool)), 80 ether, "collateral held");
    }

    /// Inside the grace period nothing changes: an unpaid position reverts DebtNotZero and
    /// a repaid one closes and withdraws.
    function test_patched_closeInsideGracePeriod() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        User user = e.user();
        vm.store(address(pool), bytes32(GRACE_SLOT), bytes32(uint256(72 hours)));
        _post(e, 80 ether);

        _setDebt(pool, address(user), 50 ether);
        vm.expectRevert(bytes("DebtNotZero"));
        user.close(pool);

        _setDebt(pool, address(user), 0);
        user.close(pool);
        assertFalse(pool.underLiquidation(address(user)), "flag cleared");
        user.withdraw(pool);
        assertEq(e.collateral().balanceOf(address(user)), 80 ether, "withdrawn");
    }
}
