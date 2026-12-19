// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WeightedPool.setWeights
// stores second-slot multipliers at i + moreThan4Tokens, the layout QuantAMM shipped
// in commit 31636cf. Everything else is byte-for-byte the vulnerable file, including
// the Exploit, WeightedPoolFixed, and the attack run() performs.
import "../patch/src/test/44297-mismatch-in-multiplier-position-causes-incorrect-weight-calc.sol";

// Patch verification for finding 44297 (second-slot multiplier read from padding).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44297-mismatch-in-multiplier-position-causes-incorrect-weight-calc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44297PatchTest is Test {
    /// Same attack, patched pool: token 5 now includes its multiplier, so the
    /// exploit's require(currentWeight(5) == w) reverts and the overpay is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WeightedPool pool = e.pool();
        SwapToken token0 = e.token0();

        vm.expectRevert(bytes("token5 multiplier dropped"));
        e.run();

        assertEq(token0.balanceOf(address(pool)), 10 ether, "pool keeps token0");
        assertEq(token0.balanceOf(address(e)), 0, "swapper got nothing");
        assertEq(e.received(), 0, "received unset");
        console2.log("patched pool token0");
        console2.log(token0.balanceOf(address(pool)));
        console2.log("patched swapper token0");
        console2.log(token0.balanceOf(address(e)));
    }

    /// An honest six-token weight update still interpolates both slots, and a
    /// 1 token5 -> token0 swap pays 1 token0 when every multiplier is equal.
    function test_patched_equalWeightsPayOneToOne() public {
        SwapToken token0 = new SwapToken("T0");
        SwapToken token5 = new SwapToken("T5");
        WeightedPool pool = new WeightedPool(token0, token5);
        token0.mint(address(pool), 10 ether);

        int256 w = int256(1e18) / 6;
        int256 m = 0.001e18;
        int256[] memory weights = new int256[](12);
        for (uint256 i; i < 6; i++) {
            weights[i] = w;
            weights[i + 6] = m;
        }
        pool.setWeights(weights);

        int256 fair = w + m * 5;
        assertEq(pool.currentWeight(0), fair, "token0 weight");
        assertEq(pool.currentWeight(5), fair, "token5 weight");
        assertEq(pool.currentWeight(5), pool.currentWeight(0), "same weight");
        assertEq(pool.slot1(0), w, "w5");
        assertEq(pool.slot1(1), w, "w6");
        assertEq(pool.slot1(2), m, "m5 at lane 2");
        assertEq(pool.slot1(3), m, "m6 at lane 3");
        assertEq(pool.slot1(4), 0, "lane 4 unused");
        assertEq(pool.slot1(5), 0, "lane 5 unused");

        uint256 out = pool.onSwap(5, 0, 1 ether);
        assertEq(out, 1 ether, "fair out");
        assertEq(token0.balanceOf(address(this)), 1 ether, "paid 1");
        assertEq(token0.balanceOf(address(pool)), 9 ether, "pool left 9");
        console2.log("patched fair weight");
        console2.log(uint256(fair));
        console2.log("patched swap out");
        console2.log(out);
    }
}
