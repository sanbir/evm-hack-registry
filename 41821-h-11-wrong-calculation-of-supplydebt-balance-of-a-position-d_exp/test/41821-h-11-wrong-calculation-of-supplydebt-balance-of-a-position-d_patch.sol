// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): getDebtBalance returns
// debtShares.rayMul(index), the asset amount from Sherlock issue 473. Everything
// else is the vulnerable file, including Exploit.run and PoolFixed.
import {
    Exploit,
    Token,
    Pool,
    Supplier
} from "../patch/src/test/41821-h-11-wrong-calculation-of-supplydebt-balance-of-a-position-d.sol";

// Patch verification for finding 41821 (getDebtBalance returns shares plus a delta).
// The control (max repay clears a 2 token debt for 1 token on the original code) is
// the PoC's own test, test/41821-h-11-wrong-calculation-of-supplydebt-balance-of-a-position-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41821PatchTest is Test {
    /// Same run, patched pool: getDebtBalance reports 2, so the exploit's check that
    /// the report was 1 reverts and the supplier is not left short.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Pool pool = e.pool();
        Supplier supplier = e.supplier();

        assertEq(token.balanceOf(address(supplier)), 4 ether, "supplier funded");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty before run");
        assertEq(token.balanceOf(address(e)), 0, "borrower empty before run");

        vm.expectRevert(bytes("reported"));
        e.run();

        assertEq(token.balanceOf(address(supplier)), 4 ether, "supplier keeps 4");
        assertEq(token.balanceOf(address(pool)), 0, "pool not left short");
        assertEq(token.balanceOf(address(e)), 0, "borrower kept nothing");
        assertEq(e.kept(), 0, "kept rolled back");
        assertEq(pool.debtSharesOf(address(e)), 0, "no debt left open");
        assertEq(pool.paid(), 0, "payment rolled back");
        assertEq(pool.reportedDebt(), 0, "report rolled back");

        console2.log("supplier after revert", token.balanceOf(address(supplier)));
        console2.log("borrower after revert", token.balanceOf(address(e)));
        console2.log("pool after revert", token.balanceOf(address(pool)));
    }

    /// An honest borrower repays the asset debt. Max repay and an explicit payment of
    /// the asset amount both clear the shares and restore the supplier's tokens.
    /// Paying only the old share amount leaves the debt open.
    function test_patched_maxRepayPullsTheAssetDebt() public {
        (Token token, Pool pool) = _open(4 ether, 2 ether);
        assertEq(pool.debtSharesOf(address(this)), 1 ether, "2 tokens mint 1 share at index 2e27");

        pool.repay(type(uint256).max);

        assertEq(pool.trueDebtBeforePay(), 2 ether, "asset debt");
        assertEq(pool.reportedDebt(), 2 ether, "report matches the asset debt");
        assertEq(pool.reportedDebt(), pool.trueDebtBeforePay(), "report equals shares.rayMul(index)");
        assertEq(pool.paid(), 2 ether, "max repay pulled 2");
        assertEq(pool.debtSharesOf(address(this)), 0, "shares cleared");
        assertEq(token.balanceOf(address(this)), 0, "borrower kept nothing");
        assertEq(token.balanceOf(address(pool)), 4 ether, "supplier's 4 restored");
        console2.log("max repay paid", pool.paid());
        console2.log("pool after max repay", token.balanceOf(address(pool)));

        (Token tokenExact, Pool poolExact) = _open(4 ether, 2 ether);
        poolExact.repay(2 ether);
        assertEq(poolExact.reportedDebt(), 2 ether, "explicit path still reports 2");
        assertEq(poolExact.paid(), 2 ether, "explicit payment of the asset debt");
        assertEq(poolExact.debtSharesOf(address(this)), 0, "explicit payment clears");
        assertEq(tokenExact.balanceOf(address(poolExact)), 4 ether, "pool whole after explicit repay");

        (Token tokenShort, Pool poolShort) = _open(4 ether, 2 ether);
        poolShort.repay(1 ether);
        assertEq(poolShort.reportedDebt(), 2 ether, "underpayment still sees a 2 token debt");
        assertEq(poolShort.paid(), 1 ether, "only 1 was sent");
        assertEq(poolShort.debtSharesOf(address(this)), 1 ether, "1 token does not clear the share");
        assertEq(tokenShort.balanceOf(address(this)), 1 ether, "borrower still holds the unpaid token");
        assertEq(tokenShort.balanceOf(address(poolShort)), 3 ether, "pool holds 3 until the debt is paid");
        console2.log("short pay left shares", poolShort.debtSharesOf(address(this)));

        (Token tokenFour, Pool poolFour) = _open(4 ether, 4 ether);
        assertEq(poolFour.debtSharesOf(address(this)), 2 ether, "4 tokens mint 2 shares");
        poolFour.repay(type(uint256).max);
        assertEq(poolFour.reportedDebt(), 4 ether, "2 shares convert to 4 tokens");
        assertEq(poolFour.paid(), 4 ether, "max repay pulled 4");
        assertEq(poolFour.debtSharesOf(address(this)), 0, "4 token debt cleared");
        assertEq(tokenFour.balanceOf(address(this)), 0, "borrower kept nothing of the 4");
        assertEq(tokenFour.balanceOf(address(poolFour)), 4 ether, "pool restored after the 4 token repay");
        console2.log("four-token repay paid", poolFour.paid());
    }

    function _open(uint256 supplyAmt, uint256 borrowAmt) internal returns (Token token, Pool pool) {
        token = new Token();
        pool = new Pool(token);
        Supplier supplier = new Supplier();
        token.mint(address(supplier), supplyAmt);
        supplier.supply(pool, token, supplyAmt);
        pool.borrow(borrowAmt);
        token.approve(address(pool), type(uint256).max);
    }
}
