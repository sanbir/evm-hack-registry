// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Lender.increaseDebt no longer
// mints free-debt shares 1:1 when totalFreeDebt == 0 but residual shares remain. It prices
// the pool as if it held 1 wei of debt (shares = amount * totalFreeDebtShares), the fix
// Monolith merged in PR #34. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke.sol";

// Patch verification for finding 64955 (Monolith free-debt rounding -> unbacked borrow).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64955-h-1-user-can-abuse-rounding-issue-in-order-to-borrow-unbacke_exp.sol.
//
// Run offline: forge test --offline -vv
contract MonolithRoundingPatchTest is Test {
    address constant WHALE = address(0xA11CE);
    address constant USER2 = address(0xB0B);

    /// Same attack, patched Lender: USER2's 1e27 borrow into the pool with 1e32 residual shares
    /// now gets 1e27 * 1e32 = 1e59 shares (almost the whole pool) instead of 1e27. Its debt is
    /// the full 1e27, and computing it (1e59 shares * 1e27 debt) exceeds uint256: the exploit's
    /// getDebtOf(USER2) call panics with an arithmetic overflow and the whole run, the 1e27
    /// mint included, is rolled back. (The real Lender's post-borrow debt check does the same
    /// multiplication with solmate's mulDivUp, so the same borrow reverts there too.)
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Lender lender = e.lender();
        MockERC20 coin = e.coin();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Nothing was minted and no debt was booked.
        assertEq(coin.balanceOf(USER2), 0, "no coins minted to USER2");
        assertEq(lender.freeDebtShares(USER2), 0, "no shares for USER2");
        assertEq(lender.totalFreeDebt(), 0, "no free debt booked");
        assertEq(e.borrowed(), 0, "exploit recorded no borrow");
    }

    /// The patched branch through the contract: residual shares with zero free debt, then an honest
    /// 1e27 borrow. The borrower gets 1e27 * 1e9 = 1e36 shares, all but 1e9 of the pool, and owes
    /// the full 1e27; the residual holder's stake in the new debt is 1 wei. (1e9 residual shares keep
    /// the pool's shares/debt ratio at the synthetic's 1e9 debasement threshold, so _maybeDebase does
    /// not run; see the note on it in the write-up.)
    function test_patched_residualPoolBorrowCarriesFullDebt() public {
        MockERC20 col = new MockERC20("COL", "COL");
        MockERC20 coin = new MockERC20("mUSD", "mUSD");
        Lender lender = new Lender(col, coin);
        col.mint(address(this), 1e30);
        col.approve(address(lender), type(uint256).max);
        lender.setRedemptionStatus(WHALE, true);
        lender.setRedemptionStatus(USER2, true);
        lender.materializeResidualFreeShares(WHALE, 1e9);

        lender.adjust(USER2, int256(1e23), int256(1e27));
        assertEq(coin.balanceOf(USER2), 1e27, "USER2 received 1e27");
        assertEq(lender.freeDebtShares(USER2), 1e36, "1e27 * 1e9 shares");
        assertEq(lender.getDebtOf(USER2), 1e27, "USER2 owes the full 1e27");
        assertEq(lender.getDebtOf(WHALE), 1, "residual holder picks up 1 wei");
        assertEq(lender.totalFreeDebt(), 1e27, "total free debt 1e27");
    }

    /// Honest users in a normal pool are unaffected: the first borrower gets shares 1:1, the
    /// second gets shares at the pool's price, and each owes exactly what it borrowed.
    function test_patched_freeDebtBorrowStillWorks() public {
        MockERC20 col = new MockERC20("COL", "COL");
        MockERC20 coin = new MockERC20("mUSD", "mUSD");
        Lender lender = new Lender(col, coin);
        col.mint(address(this), 1e30);
        col.approve(address(lender), type(uint256).max);
        lender.setRedemptionStatus(WHALE, true);
        lender.setRedemptionStatus(USER2, true);

        lender.adjust(WHALE, int256(1e24), int256(1e22));
        assertEq(lender.freeDebtShares(WHALE), 1e22, "first borrow mints 1:1");
        assertEq(lender.getDebtOf(WHALE), 1e22, "whale owes 1e22");

        lender.adjust(USER2, int256(1e24), int256(3e22));
        assertEq(coin.balanceOf(USER2), 3e22, "USER2 received 3e22");
        assertEq(lender.getDebtOf(USER2), 3e22, "USER2 owes 3e22");
        assertEq(lender.getDebtOf(WHALE), 1e22, "whale's debt unchanged");
        assertEq(lender.totalFreeDebt(), 4e22, "total free debt 4e22");
        assertEq(lender.totalFreeDebtShares(), 4e22, "total shares 4e22");
    }
}
