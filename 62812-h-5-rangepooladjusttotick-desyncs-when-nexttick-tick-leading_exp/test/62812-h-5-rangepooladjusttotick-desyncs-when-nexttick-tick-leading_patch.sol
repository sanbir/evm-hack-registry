// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RangePool.adjustToTick
// breaks only when nextTick < tick (BMX's fix, deli-swap-contracts PR #19), so a
// price that lands on an initialized tick crosses it, and a downward move that
// crossed the target tick stores the post-cross tick nextTick - 1. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading.sol";

// Patch verification for finding 62812 (Sherlock BMX H-5).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading_exp.sol.
//
// Run: cd 62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading_exp && forge test --offline -vv
contract Finding62812PatchTest is Test {
    address constant HONEST = address(0xBEEF);
    address constant LP = address(0xA77);

    function _pool() internal returns (FeeToken fees, RangePool pool) {
        fees = new FeeToken();
        pool = new RangePool();
        pool.configure(fees, HONEST, LP);
    }

    /// Same attack, patched pool: the swap onto tick 60 crosses it, the gauge stores
    /// 59, and the exploit's own desync check reverts. Replaying the same steps without
    /// that check pays the 100e18 to the in-range [0, 60) position, not [60, 120).
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken fees = e.fees();
        RangePool pool = e.pool();

        vm.expectRevert(bytes("not desynced"));
        e.run();
        assertEq(fees.balanceOf(address(e)), 0, "attacker paid nothing");
        assertEq(fees.balanceOf(HONEST), 0, "nothing minted");

        // The same steps, without the exploit's require: the fee goes to the honest LP.
        pool.configure(fees, HONEST, address(e));
        pool.onSwap(60);
        assertEq(pool.tick(), 59, "post-cross tick");
        assertTrue(pool.crossed(), "tick 60 crossed");
        assertEq(pool.liquidity(), 0, "liquidityNet of tick 60 removed");
        pool.pay(e.N());
        assertEq(fees.balanceOf(address(e)), 0, "out-of-range position paid 0");
        assertEq(fees.balanceOf(HONEST), 100 ether, "in-range position paid 100e18");
        emit log_named_uint("honest LP fee", fees.balanceOf(HONEST));
    }

    /// A swap that stops inside [60, 120) does not cross anything: the stored tick is the
    /// target and the [60, 120) position is correctly the one paid.
    function test_patched_swapInsideRangeKeepsTarget() public {
        (FeeToken fees, RangePool pool) = _pool();
        pool.onSwap(70);
        assertEq(pool.tick(), 70, "tick");
        assertFalse(pool.crossed(), "no cross");
        assertEq(pool.liquidity(), 100, "liquidity unchanged");
        pool.pay(100 ether);
        assertEq(fees.balanceOf(LP), 100 ether, "in-range [60, 120) paid");
        assertEq(fees.balanceOf(HONEST), 0, "out-of-range [0, 60) paid 0");
    }

    /// A swap past tick 60 crosses it and stores the target tick, as before the fix.
    function test_patched_swapPastTickCrosses() public {
        (FeeToken fees, RangePool pool) = _pool();
        pool.onSwap(30);
        assertEq(pool.tick(), 30, "tick");
        assertTrue(pool.crossed(), "crossed 60");
        pool.pay(100 ether);
        assertEq(fees.balanceOf(HONEST), 100 ether, "in-range [0, 60) paid");
        assertEq(fees.balanceOf(LP), 0, "out-of-range [60, 120) paid 0");
    }

    /// An upward move still stores the target tick (the post-cross rule applies only
    /// when moving down).
    function test_patched_upwardMoveStoresTarget() public {
        (, RangePool pool) = _pool();
        pool.adjustToTick(60, 100);
        assertEq(pool.tick(), 100, "tick");
        assertFalse(pool.crossed(), "no cross");
    }
}
