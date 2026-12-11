// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge._calculatePendingRewards
// sets userShare to userShare * boost / WEIGHT_PRECISION when the boost is non-zero, as the
// Pashov recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i.sol";

// Patch verification for finding 66157 (Pashov C-03, Regnum Aurum BaseGauge).
// The control (Alice is paid 20000 wei on the original code) is the PoC's own test,
// test/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66157PatchTest is Test {
    /// Same run, patched gauge: the pending reward is the 100 ether share scaled by the 2x
    /// boost (200 ether), not the 20000 basis points. The exploit's check that the preview
    /// is 20000 fails, and Alice can then claim the full 200 ether.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 reward = e.reward();
        BaseGauge gauge = e.gauge();

        vm.expectRevert(bytes("preview was not the boost bps"));
        e.run();

        // The run was rolled back: nothing was paid as 20000 wei dust.
        assertEq(reward.balanceOf(address(e)), 0, "no dust payout");
        assertEq(reward.balanceOf(address(gauge)), 200 ether, "gauge still funded");

        // The pending reward is the boosted share, and claiming it pays Alice in full.
        assertEq(gauge._calculatePendingRewards(address(e)), 200 ether, "100 ether * 20000 / 10000");
        uint256 paid = gauge.getReward(address(e));
        assertEq(paid, 200 ether, "paid the boosted reward");
        assertEq(reward.balanceOf(address(e)), 200 ether, "alice holds 200 ether");
        assertEq(reward.balanceOf(address(gauge)), 0, "gauge paid out everything owed");
        console2.log("patched payout to Alice");
        console2.log(paid);
    }

    /// The patched gauge (scaleBoost = false) now pays the same as the scaling gauge for any
    /// share: base share * 2x boost, in token units.
    function test_patched_boostScalesTheShare() public {
        MockERC20 reward = new MockERC20();
        BaseGauge patched = new BaseGauge(reward, false);
        BaseGauge scaling = new BaseGauge(reward, true);
        address bob = makeAddr("bob");
        address carol = makeAddr("carol");

        patched.seed(bob, 500 ether, 30 ether);
        scaling.seed(carol, 500 ether, 30 ether);
        reward.mint(address(patched), 60 ether);
        reward.mint(address(scaling), 60 ether);

        assertEq(patched._calculatePendingRewards(bob), 60 ether, "30 ether share * 2x");
        assertEq(patched._calculatePendingRewards(bob), scaling._calculatePendingRewards(carol), "same as scaling gauge");

        uint256 paid = patched.getReward(bob);
        assertEq(paid, 60 ether, "paid");
        assertEq(reward.balanceOf(bob), 60 ether, "bob balance");
        assertEq(reward.balanceOf(address(patched)), 0, "gauge emptied");

        // A small share is scaled too, not replaced: 1 wei of base share becomes 2 wei.
        BaseGauge tiny = new BaseGauge(reward, false);
        tiny.seed(bob, 1 ether, 1);
        assertEq(tiny._calculatePendingRewards(bob), 2, "1 wei * 2x");
    }
}
