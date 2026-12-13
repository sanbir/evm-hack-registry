// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {SecuredFiExploit} from "./SecuredFi_exp.sol";

// Patch test for the Secured Finance incident. The order-book red-black tree
// (OrderStatisticsTreeLib) is inlined into OrderActionLogic, the library the WBTC
// LendingMarket delegatecalls for executeOrder / cancelOrder / cleanUpOrders. The patched
// runtime is OrderActionLogic recompiled with patch/src's OrderStatisticsTreeLib, whose
// dropLeft / dropRight unlink matched nodes with a red-black delete instead of relinking them
// and calling rotateTreeToLeft / rotateTreeToRight (built by scripts/build-poc-patch.mjs).

interface IController {
    function executeOrder(bytes32 ccy, uint256 maturity, uint8 side, uint256 amount, uint256 unitPrice)
        external
        returns (bool);
    function cancelOrder(bytes32 ccy, uint256 maturity, uint48 orderId) external returns (bool);
    function cleanUpFunds(bytes32 ccy, address user) external returns (uint256 activeOrderCount);
}

interface IVault {
    function deposit(bytes32 ccy, uint256 amount) external payable;
}

interface IMarket {
    function getLendOrderIds(uint8 orderBookId, address user)
        external
        view
        returns (uint48[] memory activeOrderIds, uint48[] memory inActiveOrderIds);
    function getBorrowOrderIds(uint8 orderBookId, address user)
        external
        view
        returns (uint48[] memory activeOrderIds, uint48[] memory inActiveOrderIds);
}

interface IFutureValueVault {
    function getBalance(uint8 orderBookId, address user) external view returns (int256 balance, uint256 maturity);
}

address constant CTRL = 0x35e9D8e0223A75E51a67aa731127C91Ea0779Fe2;
address constant VAULT = 0xB74749b2213916b1dA3b869E41c7c57f1db69393;
address constant WBTC_ADDR = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
address constant MARKET = 0x2Dcb346FD48e5EA28Bb6812df0A8d4c2Cd006feB; // WBTC LendingMarket (proxy)
address constant FV_VAULT = 0x688c8DcBe51032baa72758a7aE54a1d29fbaA99C; // WBTC FutureValueVault (proxy)
uint8 constant ORDER_BOOK_ID = 16; // order book of the 1830211200 WBTC maturity
bytes32 constant CCY = bytes32("WBTC");
uint256 constant MATURITY = 1830211200;

// An order-book user: deposits WBTC into the TokenVault and places / cancels orders.
contract Trader {
    function deposit(uint256 amount) external {
        IERC20(WBTC_ADDR).approve(VAULT, type(uint256).max);
        IVault(VAULT).deposit(CCY, amount);
    }

    function order(uint8 side, uint256 amount, uint256 unitPrice) public {
        IController(CTRL).executeOrder(CCY, MATURITY, side, amount, unitPrice);
    }

    function cancel(uint48 orderId) public {
        IController(CTRL).cancelOrder(CCY, MATURITY, orderId);
    }

    function cleanUp() external returns (uint256) {
        return IController(CTRL).cleanUpFunds(CCY, address(this));
    }

    // The exploit's phase-1 order sequence (test/SecuredFi_exp.sol lines 196-207), without the
    // withdraw: the unit-price-3 lend (order 3) and the orders whose matching and cancellation
    // leave the tree in the state the incident depends on.
    function phase1() external {
        order(0, 99998, 3);
        order(0, 1, 9500);
        order(0, 1, 1);
        order(0, 1, 9200);
        order(0, 1, 9300);
        order(0, 1, 2);
        cancel(5);
        order(1, 2, 9300);
        order(0, 1, 9400);
        order(0, 1, 9100);
        order(1, 1, 9400);
        cancel(8);
    }
}

contract SecuredFi_patch is Test {
    IERC20 internal constant WBTC = IERC20(WBTC_ADDR);
    address internal constant ORDER_ACTION_LOGIC = 0x41eb72013fD9B65fB9b9bBfA36894ca3a630750B;
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x41eb72013fd9b65fb9b9bbfa36894ca3a630750b.hex";
    uint48 internal constant CHEAP_LEND_ID = 3; // the exploit's unit-price-3 lend

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_914_191);
        vm.roll(25_914_192);
        vm.warp(1_788_648_191);
    }

    function _applyPatch() internal {
        vm.etch(ORDER_ACTION_LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _isActiveLend(address user, uint48 id) internal view returns (bool) {
        (uint48[] memory active,) = IMarket(MARKET).getLendOrderIds(ORDER_BOOK_ID, user);
        for (uint256 i; i < active.length; ++i) {
            if (active[i] == id) return true;
        }
        return false;
    }

    function _isActiveBorrow(address user, uint48 id) internal view returns (bool) {
        (uint48[] memory active,) = IMarket(MARKET).getBorrowOrderIds(ORDER_BOOK_ID, user);
        for (uint256 i; i < active.length; ++i) {
            if (active[i] == id) return true;
        }
        return false;
    }

    function _fv(address user) internal view returns (int256 fv) {
        (fv,) = IFutureValueVault(FV_VAULT).getBalance(ORDER_BOOK_ID, user);
    }

    function _runPhase1() internal returns (Trader t) {
        t = new Trader();
        deal(WBTC_ADDR, address(t), 91_000_000);
        t.deposit(91_000_000);
        t.phase1();
    }

    // ---- control: the original code ----

    function test_vulnerable_drainsVaultWbtc() public {
        SecuredFiExploit exploit = new SecuredFiExploit();
        uint256 vaultBefore = WBTC.balanceOf(VAULT);
        exploit.attack();
        emit log_named_decimal_uint("vault WBTC before", vaultBefore, 8);
        emit log_named_decimal_uint("vault WBTC after", WBTC.balanceOf(VAULT), 8);
        emit log_named_decimal_uint("attacker WBTC", WBTC.balanceOf(address(exploit)), 8);
        assertGt(WBTC.balanceOf(address(exploit)), 0.5e8);
    }

    // The mechanism on the original code: cancelOrder(8) detaches the resting unit-price-3 lend
    // from the tree, so it reads as filled and cleanUpFunds credits its future value.
    function test_vulnerable_restingLendSettledAsFilled() public {
        Trader t = _runPhase1();
        assertFalse(_isActiveLend(address(t), CHEAP_LEND_ID), "order 3 orphaned");
        t.cleanUp();
        emit log_named_int("future value credited", _fv(address(t)));
        assertGt(_fv(address(t)), 300_000_000, "phantom future value minted");
    }

    // ---- patched code ----

    function test_patched_exploitBlocked() public {
        _applyPatch();
        SecuredFiExploit exploit = new SecuredFiExploit();
        uint256 vaultBefore = WBTC.balanceOf(VAULT);
        // The exploit's _clean() declares cleanUpFunds as returning bool. On the patched code the
        // unit-price-3 lend is still active, cleanUpFunds returns 3 active orders, and decoding
        // that return value reverts the attack transaction (empty revert data).
        vm.expectRevert(bytes(""));
        exploit.attack();
        emit log_named_decimal_uint("vault WBTC before", vaultBefore, 8);
        emit log_named_decimal_uint("vault WBTC after", WBTC.balanceOf(VAULT), 8);
        emit log_named_decimal_uint("attacker WBTC", WBTC.balanceOf(address(exploit)), 8);
        assertEq(WBTC.balanceOf(VAULT), vaultBefore, "vault keeps its WBTC");
        assertEq(WBTC.balanceOf(address(exploit)), 0, "no WBTC kept");
    }

    // The same phase-1 orders on the patched code, without the exploit's return-type artifact:
    // the unit-price-3 lend stays in the book and no future value is credited for it.
    function test_patched_restingLendStaysActive() public {
        _applyPatch();
        Trader t = _runPhase1();
        assertTrue(_isActiveLend(address(t), CHEAP_LEND_ID), "order 3 still resting");
        uint256 active = t.cleanUp();
        emit log_named_uint("active orders after cleanUpFunds", active);
        emit log_named_int("future value credited", _fv(address(t)));
        assertEq(active, 3, "orders 3, 6 and 10 are still active");
        assertLt(_fv(address(t)), 10, "no phantom future value (dust at most)");
    }

    // An honest lender and borrower: the patched book still matches, cancels and settles.
    function test_patched_orderBookStillMatchesAndSettles() public {
        _applyPatch();
        Trader alice = new Trader();
        Trader bob = new Trader();
        deal(WBTC_ADDR, address(alice), 3_000_000);
        deal(WBTC_ADDR, address(bob), 3_000_000);
        alice.deposit(3_000_000);
        bob.deposit(3_000_000);

        alice.order(0, 1_000_000, 9500); // order 3
        alice.order(0, 1_000_000, 9300); // order 4
        alice.order(0, 1_000_000, 9100); // order 5
        bob.order(1, 1_000_000, 9500); // fills alice's 9500 lend
        alice.cancel(4); // removes the 9300 node from the tree

        assertFalse(_isActiveLend(address(alice), 3), "filled order is inactive");
        assertFalse(_isActiveLend(address(alice), 4), "canceled order is gone");
        assertTrue(_isActiveLend(address(alice), 5), "resting order stays active");

        assertEq(alice.cleanUp(), 1, "one active order left");
        int256 aliceFv = _fv(address(alice));
        emit log_named_int("alice future value", aliceFv);
        emit log_named_int("bob future value", _fv(address(bob)));
        // 1_000_000 lent at 9500 => 1_000_000 * 10000 / 9500 future value
        assertApproxEqAbs(aliceFv, int256(uint256(1_000_000) * 10_000 / 9500), 1);
        assertLt(_fv(address(bob)), 0, "bob owes future value");
    }

    // The other side of the book: a lend sweeps borrow orders from the lowest unit price up
    // (dropLeft), consumes one node fully and one partially, and the rest still rests and cancels.
    // The settled future values match the original code's for the same honest flow.
    function test_patched_lendSweepsBorrowOrders() public {
        uint256 snap = vm.snapshotState();
        (int256 aliceFvOrig, int256 bobFvOrig) = _lendSweep();
        vm.revertToState(snap);

        _applyPatch();
        (int256 aliceFv, int256 bobFv) = _lendSweep();
        emit log_named_int("alice future value", aliceFv);
        emit log_named_int("bob future value", bobFv);
        assertEq(aliceFv, aliceFvOrig, "same lender future value as the original code");
        assertEq(bobFv, bobFvOrig, "same borrower future value as the original code");
        // 500_000 at 9000 plus 250_000 at 9100, less the taker's order fee
        assertGt(aliceFv, 800_000);
        assertLt(bobFv, -800_000);
    }

    function _lendSweep() internal returns (int256 aliceFv, int256 bobFv) {
        Trader alice = new Trader();
        Trader bob = new Trader();
        deal(WBTC_ADDR, address(alice), 3_000_000);
        deal(WBTC_ADDR, address(bob), 3_000_000);
        alice.deposit(3_000_000);
        bob.deposit(3_000_000);

        bob.order(1, 500_000, 9000); // order 3
        bob.order(1, 500_000, 9100); // order 4
        bob.order(1, 500_000, 9200); // order 5
        bob.order(1, 500_000, 9300); // order 6
        alice.order(0, 750_000, 9100); // fills order 3 and half of order 4
        bob.cancel(6); // removes the 9300 node from the tree

        assertFalse(_isActiveBorrow(address(bob), 3), "filled order is inactive");
        assertTrue(_isActiveBorrow(address(bob), 4), "partially filled order still rests");
        assertTrue(_isActiveBorrow(address(bob), 5), "untouched order still rests");
        assertFalse(_isActiveBorrow(address(bob), 6), "canceled order is gone");
        assertEq(bob.cleanUp(), 2, "two borrow orders left");
        alice.cleanUp();
        aliceFv = _fv(address(alice));
        bobFv = _fv(address(bob));
    }
}
