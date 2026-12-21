// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IncentiveLogic stores
// rewardPerTokenStored as uint256 and assigns _newRewardPerToken() without toUint96(),
// the widening Paladin shipped (Valkyrie commits 6bb56b5 and d7275a2). Everything else
// is byte-for-byte the vulnerable file, including IncentiveLogicFixed, the Exploit and
// the run it performs.
import "../patch/src/test/61553-reward-tokens-can-become-inaccessible-due-to-revert-when-rew.sol";

// Patch verification for finding 61553 (uint96 downcast of rewardPerTokenStored).
// The control (claim reverts and 10 ether stay in the logic contract on the original
// code) is the PoC's own test,
// test/61553-reward-tokens-can-become-inaccessible-due-to-revert-when-rew_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61553PatchTest is Test {
    /// Same run, patched logic: claim stores 1e29 and pays the LP 10 RWD, so the run's
    /// own check that the claim reverted fails and nothing is left locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        IncentiveLogic logic = e.logic();
        RewardToken token = e.token();

        vm.expectRevert(bytes("claim did not revert"));
        e.run();

        // The run was rolled back: nothing deposited, nothing stuck.
        assertEq(token.balanceOf(address(logic)), 0, "logic holds nothing after the rollback");
        assertEq(token.balanceOf(LP), 0, "LP untouched by the rolled-back run");

        // The same steps the run performs, on the same patched logic: the Exploit still
        // holds the 10 RWD minted in its constructor. Record liquidity, deposit for 1
        // second, then claim for the LP.
        vm.startPrank(address(e));
        logic.notifyLiquidity(LIQUIDITY);
        token.approve(address(logic), 10 ether);
        logic.depositRewards(10 ether, 1);
        vm.stopPrank();
        uint256 raw = logic._newRewardPerToken();
        assertGt(raw, type(uint96).max, "raw reward-per-token still exceeds uint96");

        uint256 paid = logic.claim(LP);
        assertEq(paid, 10 ether, "claim pays 10 ether");
        assertEq(token.balanceOf(LP), 10 ether, "LP received the rewards");
        assertEq(token.balanceOf(address(logic)), 0, "logic was emptied");
        assertTrue(logic.updated(), "reward state stored");
        (uint256 stored,,,) = logic.reward();
        assertEq(stored, raw, "uint256 accumulator stored");
        console2.log("patched: LP received", token.balanceOf(LP));
        console2.log("patched: logic left", token.balanceOf(address(logic)));
        console2.log("patched: stored rewardPerToken", stored);
    }

    /// The patched claim still works for an honest LP: the same 6-decimal liquidity and
    /// 10 RWD deposit pay out in full, and a deposit whose accumulator fits in uint96
    /// still pays the matching share.
    function test_patched_claimPaysTheRewards() public {
        RewardToken token = new RewardToken();
        IncentiveLogic logic = new IncentiveLogic(token);
        token.mint(address(this), 10 ether);
        logic.notifyLiquidity(LIQUIDITY);
        token.approve(address(logic), 10 ether);
        logic.depositRewards(10 ether, 1);

        uint256 paid = logic.claim(LP);
        assertEq(paid, 10 ether, "wider type pays 10 ether");
        assertEq(token.balanceOf(LP), 10 ether, "LP received the rewards");
        assertEq(token.balanceOf(address(logic)), 0, "logic was emptied");
        assertEq(logic.userLiquidity(), LIQUIDITY, "LP liquidity unchanged");
        assertEq(logic.totalLiquidity(), LIQUIDITY, "pool liquidity unchanged");

        // A smaller deposit whose scaled accumulator still fits in uint96 pays too.
        RewardToken token2 = new RewardToken();
        IncentiveLogic logic2 = new IncentiveLogic(token2);
        token2.mint(address(this), 1);
        logic2.notifyLiquidity(LIQUIDITY);
        token2.approve(address(logic2), 1);
        logic2.depositRewards(1, 1);
        uint256 rawSmall = logic2._newRewardPerToken();
        assertLe(rawSmall, type(uint96).max, "small accumulator fits in uint96");
        uint256 paidSmall = logic2.claim(LP);
        assertEq(paidSmall, 1, "1 wei of rewards paid");
        assertEq(token2.balanceOf(LP), 1, "LP received the 1 wei");
        assertEq(token2.balanceOf(address(logic2)), 0, "small deposit paid out");
    }
}
