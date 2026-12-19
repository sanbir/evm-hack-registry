// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the negative branch of
// calculateBlockNormalisedWeight negates the multiplier before the uint256 cast,
// the change QuantAMM shipped in commit 31636cf. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/44296-incorrect-handling-of-negative-multipliers-in-quantammweight.sol";

// Patch verification for finding 44296 (negative multiplier underflow in
// QuantAMMWeightedPool.calculateBlockNormalisedWeight).
// The control (the swap reverts on the original code) is the PoC's own test,
// test/44296-incorrect-handling-of-negative-multipliers-in-quantammweight_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44296PatchTest is Test {
    uint256 internal constant TS = 1784893842;
    int256 internal constant WEIGHT = 0.15e18;
    int256 internal constant NEG_MULT = -0.001e18;
    int256 internal constant POS_MULT = 0.001e18;

    /// Same run, patched pool: onSwap succeeds, so the exploit's require(swapFailed)
    /// reverts and the falling weight is a small positive number.
    function test_patched_exploitBlocked() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        QuantAMMWeightedPool pool = e.pool();

        vm.expectRevert(bytes("negative-multiplier swap reverted"));
        e.run();

        // The demonstration rolled back. The swap that used to revert now completes.
        uint256 dt = TS; // lastUpdate stays 0
        uint256 w = pool.calculateBlockNormalisedWeight(pool.weight(), pool.multiplier(), dt);
        uint256 expected = uint256(WEIGHT) - 1784894; // mulUp(0.001e18, TS)
        assertEq(w, expected, "falling weight");
        assertGt(w, 0, "weight stays positive");
        assertLt(w, uint256(WEIGHT), "weight fell");

        uint256 out = pool.onSwap(1 ether);
        assertEq(out, 1 ether * w / 1e18, "swap output");
        assertFalse(e.swapFailed(), "run() state rolled back");
        console2.log("patched weight");
        console2.log(w);
        console2.log("patched onSwap out");
        console2.log(out);
    }

    /// Honest use of the patched weight update: a negative multiplier lowers the
    /// weight, a positive multiplier raises it, and dt = 0 leaves the stored weight.
    function test_patched_negativeAndPositiveWeightsStillWork() public {
        vm.warp(TS);
        QuantAMMWeightedPool pool = new QuantAMMWeightedPool();

        uint256 fallen = pool.calculateBlockNormalisedWeight(WEIGHT, NEG_MULT, TS);
        assertEq(fallen, uint256(WEIGHT) - 1784894, "negative branch");
        assertEq(pool.onSwap(1 ether), 1 ether * fallen / 1e18, "swap uses fallen weight");

        uint256 risen = pool.calculateBlockNormalisedWeight(WEIGHT, POS_MULT, TS);
        uint256 expectedRise = uint256(WEIGHT) + (uint256(POS_MULT) * TS) / 1e18; // mulDown
        assertEq(risen, expectedRise, "positive branch");
        assertGt(risen, uint256(WEIGHT), "positive multiplier raises weight");

        uint256 unchanged = pool.calculateBlockNormalisedWeight(WEIGHT, NEG_MULT, 0);
        assertEq(unchanged, uint256(WEIGHT), "dt = 0 keeps the stored weight");
        assertEq(pool.calculateFixed(), fallen, "calculateFixed matches the patched branch");
    }
}
