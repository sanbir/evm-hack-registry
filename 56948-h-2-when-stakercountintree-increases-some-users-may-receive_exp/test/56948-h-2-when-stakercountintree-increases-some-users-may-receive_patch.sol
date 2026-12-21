// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): on add, when
// new_t2 == old_t2, _checkBoundariesAndRecord records the new T2 boundary
// (new_t1 + new_t2), the add-path half of LayerEdge's PR #7. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/56948-h-2-when-stakercountintree-increases-some-users-may-receive.sol";

// Patch verification for finding 56948 (missed T3→T2 promotion on stake).
// The control (rank 7 stays Tier-3 on the original code) is the PoC's own test,
// test/56948-h-2-when-stakercountintree-increases-some-users-may-receive_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56948PatchTest is Test {
    /// Same run, patched staking: rank 7 is Tier-2 after 15 stakers, so the exploit's
    /// check that the victim stayed on Tier-3 reverts and no shortfall is skimmed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        LayerEdgeStaking staking = e.staking();
        address victim = e.victim();

        vm.expectRevert(bytes("still T3"));
        e.run();

        // The run was rolled back: no stakes landed, no interest paid, no skim.
        assertEq(staking.stakerCountInTree(), 0, "no stakes after revert");
        assertEq(staking.getTier(victim), 0, "victim has no stored tier");
        assertEq(token.balanceOf(address(e)), 0, "exploit skimmed nothing");
        assertEq(token.balanceOf(victim), 3000e18, "victim still holds the unstaked MIN_STAKE");
        assertEq(staking.rewardsReserve(), 100_000e18, "rewards reserve untouched");
        assertEq(e.underpay(), 0, "underpay never recorded");
        assertEq(e.victimInterest(), 0, "no interest claimed");
    }

    /// Honest 15-staker tree: rank 7 is Tier-2, a one-year claim pays 35% of MIN_STAKE,
    /// and the first and last ranks still land on Tier-1 and Tier-3.
    function test_patched_rank7PromotedAndPaidTier2Interest() public {
        MockERC20 token = new MockERC20();
        LayerEdgeStaking staking = new LayerEdgeStaking(token);
        StakerActor[15] memory actors;
        for (uint256 i = 0; i < 15; i++) {
            actors[i] = new StakerActor(staking, token);
            token.mint(address(actors[i]), 3000e18);
            actors[i].doStake(3000e18);
        }
        token.mint(address(this), 100_000e18);
        token.approve(address(staking), 100_000e18);
        staking.fundRewards(100_000e18);

        assertEq(staking.stakerCountInTree(), 15, "15 stakers");
        (uint256 t1, uint256 t2, uint256 t3) = staking.getTierCountForStakerCount(15);
        assertEq(t1, 3, "T1 count");
        assertEq(t2, 4, "T2 count");
        assertEq(t3, 8, "T3 count");

        assertEq(staking.getTier(address(actors[0])), 1, "rank 1 is T1");
        assertEq(staking.getTier(address(actors[2])), 1, "rank 3 is T1");
        assertEq(staking.getTier(address(actors[3])), 2, "rank 4 is T2");
        assertEq(staking.getTier(address(actors[6])), 2, "rank 7 is T2");
        assertEq(staking.getUserAPY(address(actors[6])), 35e18, "rank 7 APY 35%");
        assertEq(staking.getTier(address(actors[7])), 3, "rank 8 is T3");
        assertEq(staking.getTier(address(actors[14])), 3, "rank 15 is T3");

        uint256 before = token.balanceOf(address(actors[6]));
        uint256 paid = actors[6].doClaimOneYear();
        assertEq(paid, 3000e18 * 35 / 100, "one year at 35%");
        assertEq(token.balanceOf(address(actors[6])), before + paid, "victim received T2 interest");
        assertEq(staking.rewardsReserve(), 100_000e18 - paid, "reserve paid the T2 year");
    }
}
