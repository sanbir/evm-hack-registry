// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.borrow() keeps
// the `balanceIncrease` that DebtToken.mint returns and adds it to rawDebtBalance with
// the new principal, as the Pashov recommendation asks. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov.sol";

// Patch verification for finding 63402 (RegnumAurum H-02, dust borrow erases accrued
// interest). The control (the interest is erased on the original code) is the PoC's own
// test, test/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract BorrowersAvoidInterestPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant INDEX0 = 1e18;
    uint256 internal constant INDEX1 = 105e16; // +5% interest
    uint256 internal constant A = 1000 ether;
    uint256 internal constant B = 20 ether;

    /// Same run, patched pool: the dust borrow no longer erases the 50 crvUSD of
    /// interest, so the exploit finds nothing erased and its run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("no interest erased"));
        e.run();

        // The run was rolled back: nothing recorded as unpaid interest.
        assertEq(e.erasedInterest(), 0, "no interest erased");
        assertEq(e.sinkMarkerBalance(), 0, "no UNPAID-crvUSD marked");
        assertEq(e.markerAddr(), address(0), "marker never survived the revert");

        // The exploit's sequence on its own, against the patched LendingPool:
        // borrow 1000 at I0, 5% accrues, borrow 20 dust.
        (LendingPool pool, DebtToken debt,) = _deployPool();
        pool.borrow(A, address(0), "");
        pool.accrueInterest(INDEX1);
        uint256 beforeDust = pool.positionScaledDebt(address(this));
        pool.borrow(B, address(0), "");
        uint256 afterDust = pool.positionScaledDebt(address(this));

        assertEq(beforeDust, 1050 ether, "pre-dust debt = principal + interest");
        assertEq(afterDust, 1070 ether, "post-dust debt keeps the 50 interest");
        assertEq(afterDust, beforeDust + B, "dust adds exactly the dust");
        // The pool's tracked debt matches what the debt token minted.
        assertEq(afterDust, debt.debtBalance(address(this)), "pool and debt token agree");
        console2.log("patched debt after dust borrow");
        console2.log(afterDust);
    }

    /// Honest borrowing still works: the first borrow books exactly the principal and
    /// pays it out, a borrow with no accrual adds only the new principal, and interest
    /// accrued between borrows carries over each time.
    function test_patched_borrowTracksPrincipalAndInterest() public {
        (LendingPool pool, DebtToken debt, MiniToken crvUSD) = _deployPool();

        assertEq(pool.positionScaledDebt(address(this)), 0, "no position yet");
        pool.borrow(A, address(0), "");
        assertEq(crvUSD.balanceOf(address(this)), A, "borrowed crvUSD paid out");
        (uint256 idx, uint256 raw) = pool.positions(address(this));
        assertEq(idx, INDEX0, "position index set");
        assertEq(raw, A, "raw debt = principal");

        // No accrual: a second borrow adds only its principal.
        pool.borrow(B, address(0), "");
        assertEq(pool.positionScaledDebt(address(this)), A + B, "no interest, no change");
        assertEq(crvUSD.balanceOf(address(this)), A + B, "both borrows paid out");

        // Two accrual periods, each followed by a borrow: interest compounds into the debt.
        pool.accrueInterest(INDEX1);                // 1020 * 1.05 = 1071
        pool.borrow(B, address(0), "");             // + 20 = 1091
        assertEq(pool.positionScaledDebt(address(this)), 1091 ether, "first period interest kept");
        pool.accrueInterest(11025e14);              // 1.1025 = 1.05 * 1.05 -> 1091 * 1.05 = 1145.55
        assertEq(pool.positionScaledDebt(address(this)), 114555e16, "accrues on the carried debt");
        pool.borrow(B, address(0), "");             // + 20 = 1165.55
        assertEq(pool.positionScaledDebt(address(this)), 116555e16, "second period interest kept");
        assertEq(pool.positionScaledDebt(address(this)), debt.debtBalance(address(this)), "pool and debt token agree");
    }

    function _deployPool() internal returns (LendingPool pool, DebtToken debt, MiniToken crvUSD) {
        crvUSD = new MiniToken("crvUSD", "crvUSD");
        debt = new DebtToken();
        RToken rToken = new RToken(crvUSD);
        pool = new LendingPool(address(debt), address(rToken), INDEX0);
        crvUSD.mint(address(rToken), 1_000_000 ether);
    }
}
