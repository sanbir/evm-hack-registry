// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setWeightBands and setRamp
// take dynamic `uint256[] calldata` arrays and loop over the array that was passed,
// as Pashov recommended for H-14. The Exploit sends the same calldata as before (it
// reaches the old fixed-size selectors through IPoolV1, which the patched Pool no
// longer has).
import "../patch/src/test/36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au.sol";

// Patch verification for finding 36354 (Lucidly H-14: incorrect parameters brick
// setWeightBands and setRamp). The control (both setters bricked on the original code)
// is the PoC's own test,
// test/36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36354PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Pool: the 32-slot calls no longer fail with
    /// Pool__IndexOutOfBounds (that entry point is gone), so the brick cannot be
    /// reproduced, run() reverts on its own check and nothing is recorded to SINK.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.pool().numTokens(), 3, "setup: 3-token pool");

        vm.expectRevert(bytes("setWeightBands reverted for the wrong reason"));
        e.run();

        assertFalse(e.setWeightBandsBricked(), "no brick recorded for setWeightBands");
        assertFalse(e.setRampBricked(), "no brick recorded for setRamp");
        assertEq(e.brickedFunctions(), 0, "no bricked functions recorded");
        assertEq(e.marker().balanceOf(SINK), 0, "SINK holds no BRICKED");
        assertEq(e.marker().totalSupply(), 0, "no BRICKED minted");
        emit log_named_uint("BRICKED at SINK", e.marker().balanceOf(SINK));
    }

    /// The admin of a normal 3-token pool can now set the weight bands: one entry per token.
    function test_patched_setWeightBandsConfiguresPool() public {
        Pool pool = new Pool(3);
        uint256[] memory tokens = new uint256[](3);
        uint256[] memory lower = new uint256[](3);
        uint256[] memory upper = new uint256[](3);
        for (uint256 i = 0; i < 3; i++) {
            tokens[i] = i;
            lower[i] = 0.1e18 + i;
            upper[i] = 0.2e18 + i;
        }

        pool.setWeightBands(tokens, lower, upper);

        for (uint256 i = 0; i < 3; i++) {
            (uint256 lo, uint256 up) = pool.weightBand(i);
            assertEq(lo, 0.1e18 + i, "lower band set");
            assertEq(up, 0.2e18 + i, "upper band set");
        }

        // a subset of tokens can be configured too
        uint256[] memory one = new uint256[](1);
        one[0] = 2;
        uint256[] memory lo1 = new uint256[](1);
        lo1[0] = 0.05e18;
        uint256[] memory up1 = new uint256[](1);
        up1[0] = 0.3e18;
        pool.setWeightBands(one, lo1, up1);
        (uint256 l2, uint256 u2) = pool.weightBand(2);
        assertEq(l2, 0.05e18, "single-token update");
        assertEq(u2, 0.3e18, "single-token update");
    }

    /// The admin can now start an amplification/weight ramp on a 3-token pool.
    function test_patched_setRampConfiguresPool() public {
        Pool pool = new Pool(3);
        uint256[] memory weights = new uint256[](3);
        weights[0] = 0.5e18;
        weights[1] = 0.3e18;
        weights[2] = 0.2e18;

        pool.setRamp(1e18, weights, 7 days, block.timestamp);

        assertEq(pool.amplification(), 1e18, "amplification set");
        assertEq(pool.rampDuration(), 7 days, "duration set");
        assertEq(pool.rampStart(), block.timestamp, "start set");
        assertEq(pool.rampWeight(0), 0.5e18, "weight 0 set");
        assertEq(pool.rampWeight(1), 0.3e18, "weight 1 set");
        assertEq(pool.rampWeight(2), 0.2e18, "weight 2 set");
    }

    /// The bounds check still rejects more entries than the pool has tokens.
    function test_patched_oversizedArraysStillRejected() public {
        Pool pool = new Pool(3);
        uint256[] memory four = new uint256[](4);

        vm.expectRevert(Pool.Pool__IndexOutOfBounds.selector);
        pool.setWeightBands(four, four, four);

        vm.expectRevert(Pool.Pool__IndexOutOfBounds.selector);
        pool.setRamp(1e18, four, 7 days, block.timestamp);
        assertEq(pool.amplification(), 0, "rejected ramp leaves no state");
    }
}
