// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.closeLiquidation
// enforces the grace deadline only while the position still owes debt, as the Pashov
// recommendation for H-24 asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov.sol";

// Patch verification for finding 66365 (closeLiquidation reverts on an expired grace
// period even though the debt is 0). The control (the collateral is stuck on the original
// code) is the PoC's own test,
// test/66365-h-24-unclosed-liquidation-blocks-collateral-recovery-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66365PatchTest is Test {
    uint256 internal constant LOCKED = 80 ether;
    // LendingPool storage: slot 0 collateralToken, slot 1 liquidationGracePeriod, slot 2 positions.
    uint256 internal constant GRACE_SLOT = 1;
    uint256 internal constant POSITIONS_SLOT = 2;

    function _openExpired(ERC20 token, LendingPool pool, address user) internal {
        token.mint(address(this), LOCKED);
        token.approve(address(pool), LOCKED);
        pool.openExpired(user, LOCKED);
    }

    function _setDebt(LendingPool pool, address user, uint256 debt) internal {
        // rawDebtBalance is the first field of the Position struct.
        vm.store(address(pool), keccak256(abi.encode(user, POSITIONS_SLOT)), bytes32(debt));
    }

    /// Same run, patched pool: the zero-debt close succeeds past the deadline, so the
    /// exploit's own check that the close reverted fails with "closed" and the run is
    /// rolled back. The same expired, zero-debt position then closes and withdraws its 80.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.collateral();
        LendingPool pool = e.pool();
        User user = e.user();

        vm.expectRevert(bytes("closed"));
        e.run();

        // Rolled back: nothing posted, nothing stuck.
        assertFalse(e.closeReverted(), "close did not revert");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty after rollback");

        // Build the exact state run() builds: 80 crvUSD on an expired, insured, zero-debt
        // liquidation (start 0, grace 0, block.timestamp 1).
        _openExpired(token, pool, address(user));
        assertEq(pool.debtOf(address(user)), 0, "debt 0");
        assertTrue(pool.underLiquidation(address(user)), "flag set");
        assertGt(block.timestamp, 0, "past the deadline");

        user.close(pool);
        assertFalse(pool.underLiquidation(address(user)), "flag cleared");

        user.withdraw(pool);
        assertEq(token.balanceOf(address(user)), LOCKED, "borrower recovers 80 crvUSD");
        assertEq(token.balanceOf(address(pool)), 0, "nothing left stuck in the pool");
        assertEq(pool.collateralOf(address(user)), 0, "position emptied");
        console2.log("borrower recovered (wei)");
        console2.log(token.balanceOf(address(user)));
    }

    /// The deadline still protects the liquidation while debt is owed: past the deadline
    /// with debt the close reverts GracePeriodExpired; inside the window with debt it
    /// reverts DebtNotZero; withdraw stays blocked under liquidation throughout.
    function test_patched_graceDeadlineStillEnforcedWithDebt() public {
        ERC20 token = new ERC20("crvUSD", 18);
        LendingPool pool = new LendingPool(token);
        User user = new User();
        _openExpired(token, pool, address(user));
        _setDebt(pool, address(user), 5 ether);
        assertEq(pool.debtOf(address(user)), 5 ether, "debt stored");

        // Past the deadline (start 0 + grace 0 < timestamp 1) with debt owed.
        vm.expectRevert(bytes("GracePeriodExpired"));
        user.close(pool);
        vm.expectRevert(bytes("CannotWithdrawUnderLiquidation"));
        user.withdraw(pool);

        // Inside a 72 hour window with debt owed: the debt check rejects the close.
        vm.store(address(pool), bytes32(GRACE_SLOT), bytes32(uint256(72 hours)));
        assertEq(pool.liquidationGracePeriod(), 72 hours, "grace set");
        vm.expectRevert(bytes("DebtNotZero"));
        user.close(pool);
        assertTrue(pool.underLiquidation(address(user)), "still under liquidation");
        assertEq(token.balanceOf(address(pool)), LOCKED, "collateral held while debt is owed");
    }

    /// The honest path inside the window still works: debt repaid (0) before the deadline,
    /// the close clears the flag and the withdraw pays out the full collateral.
    function test_patched_closeInsideWindowThenWithdraw() public {
        ERC20 token = new ERC20("crvUSD", 18);
        LendingPool pool = new LendingPool(token);
        User user = new User();
        _openExpired(token, pool, address(user));
        vm.store(address(pool), bytes32(GRACE_SLOT), bytes32(uint256(72 hours)));

        vm.expectRevert(bytes("CannotWithdrawUnderLiquidation"));
        user.withdraw(pool);

        user.close(pool);
        assertFalse(pool.underLiquidation(address(user)), "flag cleared");
        user.withdraw(pool);
        assertEq(token.balanceOf(address(user)), LOCKED, "full collateral returned");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
    }
}
