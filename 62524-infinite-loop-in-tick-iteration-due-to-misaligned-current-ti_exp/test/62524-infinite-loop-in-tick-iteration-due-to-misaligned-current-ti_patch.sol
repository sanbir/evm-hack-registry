// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AntiSandwichHook.runCheckpoint
// walks the ticks upward with a strict `<` bound, the fix OpenZeppelin shipped in
// uniswap-hooks PR #80 (commit 5e42129). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import {
    Exploit,
    AntiSandwichHook,
    MiniToken
} from "../patch/src/test/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti.sol";

// Patch verification for finding 62524 (infinite tick loop on a misaligned currentTick).
// The control (the loop never ends on the original code) is the PoC's own test,
// test/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti_exp.sol.
//
// Run offline: forge test --offline -vv
contract AntiSandwichHookTickDoSPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant GAS_BUDGET = 30_000_000; // full-block gas budget

    /// Same run, patched hook: the misaligned checkpoint now terminates, so the run's
    /// check that it bricked the pool fails and nothing is marked at the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AntiSandwichHook hook = e.vuln();
        MiniToken marker = MiniToken(e.markerAddr());

        vm.expectRevert(bytes("misaligned checkpoint unexpectedly terminated"));
        e.run();

        // No bricked pool is recorded.
        assertEq(marker.balanceOf(SINK), 0, "sink holds no LOCKED-POOL marker");
        assertFalse(e.misalignedReverted(), "run rolled back");

        // The same misaligned checkpoint (0 -> 5, spacing 10) under the same 30M budget
        // completes after one tick, using a tiny fraction of the gas.
        uint256 gasBefore = gasleft();
        (bool ok,) = address(hook).call{gas: GAS_BUDGET}(
            abi.encodeWithSelector(AntiSandwichHook.runCheckpoint.selector, int24(0), int24(5), int24(10))
        );
        uint256 gasUsed = gasBefore - gasleft();
        emit log_named_uint("misaligned checkpoint gas used", gasUsed);
        assertTrue(ok, "misaligned checkpoint terminates");
        assertEq(hook.iterations(), 1, "one tick walked");
        assertLt(gasUsed, 200_000, "far below the block budget");
    }

    /// The patched walk still covers the range between the two ticks in both directions,
    /// aligned or not, and does nothing when the tick has not moved.
    function test_patched_checkpointWalksTickRange() public {
        // Upward, aligned (0 -> 20): ticks 0 and 10, as the original loop walked them.
        AntiSandwichHook up = new AntiSandwichHook();
        up.runCheckpoint(0, 20, 10);
        assertEq(up.iterations(), 2, "up aligned: 2 ticks");
        assertEq(up.tickTouched(int24(10)), 10, "tick 10 recorded");

        // Upward, misaligned and far (0 -> 1005): ticks 0..1000, 101 of them, then stops.
        AntiSandwichHook far = new AntiSandwichHook();
        far.runCheckpoint(0, 1005, 10);
        assertEq(far.iterations(), 101, "up misaligned: 101 ticks");
        assertEq(far.tickTouched(int24(1000)), 1000, "tick 1000 recorded");
        assertEq(far.tickTouched(int24(1010)), 0, "stops before passing currentTick");

        // Downward, aligned (0 -> -20): walked upward from -20, ticks -20 and -10.
        AntiSandwichHook down = new AntiSandwichHook();
        down.runCheckpoint(0, -20, 10);
        assertEq(down.iterations(), 2, "down aligned: 2 ticks");
        assertEq(down.tickTouched(int24(-20)), uint256(uint24(int24(-20))), "tick -20 recorded");
        assertEq(down.tickTouched(int24(-10)), uint256(uint24(int24(-10))), "tick -10 recorded");

        // Downward, misaligned (0 -> -5): one tick, then stops.
        AntiSandwichHook downMis = new AntiSandwichHook();
        downMis.runCheckpoint(0, -5, 10);
        assertEq(downMis.iterations(), 1, "down misaligned: 1 tick");
        assertEq(downMis.tickTouched(int24(-5)), uint256(uint24(int24(-5))), "tick -5 recorded");

        // No tick movement: nothing to walk.
        AntiSandwichHook still = new AntiSandwichHook();
        still.runCheckpoint(7, 7, 10);
        assertEq(still.iterations(), 0, "same tick: no iterations");
    }
}
