// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): on removal when
// new_t2 == old_t2, _checkBoundariesAndRecord records rank old_t1+old_t2, the
// fix LayerEdge shipped in edgen-staking commit d1bf990. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce.sol";

// Patch verification for finding 56947 (incorrect tier tracking when a Tier-3
// staker exits). The control (the attack succeeds on the original code) is the
// PoC's own test, test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce_exp.sol.
//
// Run offline: forge test --offline -vv
contract LayerEdgeTierTrackingPatchTest is Test {
    uint256 constant MIN_STAKE = 3000e18;

    /// Same attack, patched staking: the Tier-3 exit demotes rank 7, live tiers
    /// are 2/4/8, and run() reverts on the PoC's buggy-count require.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 token = exploit.token();
        LayerEdgeStaking staking = exploit.staking();

        vm.expectRevert(bytes("t2 bug not triggered"));
        exploit.run();

        // run() rolled back: no overpay left the rewards reserve, exploit holds 0 EDGEN.
        assertEq(exploit.protocolLoss(), 0, "no protocol loss booked");
        assertEq(token.balanceOf(address(exploit)), 0, "exploit received no overpay");
        assertEq(staking.protocolOverpay(), 0, "overpay not measured");
        assertEq(staking.stakerCountInTree(), 0, "stakes rolled back with run()");
        assertEq(token.balanceOf(address(staking)), 100_000e18, "rewards reserve intact");
    }

    /// Honest Tier-3 exit: 15 stakers at 3/4/8, rank-10 unstakes, live tiers are 2/4/8
    /// and a one-year overpay measurement pays nothing.
    function test_patched_tier3ExitKeepsCorrectTiers() public {
        MockERC20 token = new MockERC20();
        LayerEdgeStaking staking = new LayerEdgeStaking(token);
        token.mint(address(this), 100_000e18);
        token.approve(address(staking), 100_000e18);
        staking.fundRewards(100_000e18);

        for (uint256 i = 0; i < 15; i++) {
            address user = address(uint160(i + 1));
            token.mint(user, MIN_STAKE);
            vm.startPrank(user);
            token.approve(address(staking), MIN_STAKE);
            staking.stake(MIN_STAKE);
            vm.stopPrank();
        }

        (uint256 t1, uint256 t2, uint256 t3) = staking.countLiveTiers();
        assertEq(t1, 3, "start t1");
        assertEq(t2, 4, "start t2");
        assertEq(t3, 8, "start t3");

        address unstaker = address(uint160(10));
        assertEq(staking.getTier(unstaker), 3, "rank 10 is Tier-3");
        vm.prank(unstaker);
        staking.unstake(MIN_STAKE);

        assertEq(staking.stakerCountInTree(), 14, "count 14");
        (uint256 t1s, uint256 t2s, uint256 t3s) = staking.getTierCountForStakerCount(14);
        assertEq(t1s, 2);
        assertEq(t2s, 4);
        assertEq(t3s, 8);

        (t1, t2, t3) = staking.countLiveTiers();
        assertEq(t1, 2, "live t1");
        assertEq(t2, 4, "live t2");
        assertEq(t3, 8, "live t3");
        assertEq(staking.getTier(address(uint160(7))), 3, "old last T2 demoted");

        uint256 overpay = staking.measureAndPayOverpayOneYear(address(this));
        assertEq(overpay, 0, "no extra T2 overpay");
        assertEq(token.balanceOf(address(this)), 0, "treasury drain got nothing");
    }

    /// Honest stake and full unstake still move tokens and restore the tree.
    function test_patched_stakeAndUnstakeStillWork() public {
        MockERC20 token = new MockERC20();
        LayerEdgeStaking staking = new LayerEdgeStaking(token);
        address user = address(0xBEEF);
        token.mint(user, MIN_STAKE);

        vm.startPrank(user);
        token.approve(address(staking), MIN_STAKE);
        staking.stake(MIN_STAKE);
        vm.stopPrank();

        assertEq(staking.stakerCountInTree(), 1, "one staker");
        assertEq(staking.getTier(user), 1, "sole staker is Tier-1");
        assertEq(token.balanceOf(address(staking)), MIN_STAKE, "stake pulled");
        assertEq(token.balanceOf(user), 0, "user deposited");

        vm.prank(user);
        staking.unstake(MIN_STAKE);

        assertEq(staking.stakerCountInTree(), 0, "tree empty");
        assertEq(token.balanceOf(user), MIN_STAKE, "stake returned");
        assertEq(token.balanceOf(address(staking)), 0, "staking holds 0");
    }
}
