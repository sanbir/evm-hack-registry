// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): unstakePrincipal no longer calls
// updateReward (removed with its assert) and pays getRewardForStakingStore directly, as DIA did
// in lumina-staking commit d151d961, with the reward computed before the principal decrease.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import {
    DIAWhitelistedStaking,
    Exploit,
    StakeToken
} from "../patch/src/test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para.sol";

// Patch verification for finding 57919 (DIAWhitelistedStaking updateReward assert).
// The control (the second unstake reverts and 5,000 stays locked on the original code) is the
// PoC's own test, test/57919-rewards-claiming-may-fail-due-to-potentially-decreasing-para_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57919PatchTest is Test {
    /// Same attack, patched staking. run() ends with require(secondReverted): the second unstake
    /// now succeeds, so that check reverts and the whole run is rolled back. Replaying the same
    /// calls step by step shows the remaining 5,000 is paid out and nothing stays locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIAWhitelistedStaking staking = e.staking();

        vm.expectRevert(bytes("second unstake reverts"));
        e.run();
        assertEq(token.balanceOf(address(staking)), 0, "run rolled back: nothing held by staking");

        // The same calls as run(), from this contract, against the same patched staking.
        token.mint(address(this), 11_000 ether);
        token.transfer(address(staking), 11_000 ether);
        uint256 index = staking.stake(10_000 ether);

        staking.unstakePrincipal(index, 5_000 ether);
        assertEq(staking.principalOf(index), 5_000 ether, "half still staked");
        assertEq(staking.rewardOf(index), 1_000 ether, "first payout was the 10-day reward");
        assertEq(token.balanceOf(address(this)), 6_000 ether, "first half plus 1000 reward");
        emit log_named_decimal_uint("after first unstake, user", token.balanceOf(address(this)), 18);

        // On the original code this call reverts in assert(0 >= 1000).
        staking.unstakePrincipal(index, 5_000 ether);
        assertEq(staking.principalOf(index), 0, "principal fully returned");
        assertEq(token.balanceOf(address(staking)), 0, "nothing locked");
        assertEq(token.balanceOf(address(this)), 11_000 ether, "principal plus 1000 reward");
        emit log_named_decimal_uint("after second unstake, user", token.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("after second unstake, staking", token.balanceOf(address(staking)), 18);
    }

    /// The patched staking still pays rewards: after a partial unstake the remaining principal
    /// accrues again from the reset start time, and each payout counts only the new days.
    function test_patched_rewardsAccrueAfterPartialUnstake() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking staking = new DIAWhitelistedStaking(token, 100);
        token.mint(address(staking), 11_000 ether + 250 ether + 50 ether);
        uint256 index = staking.stake(10_000 ether);

        // 10 stored days on 10,000 at 100 bps per day: 1,000.
        staking.unstakePrincipal(index, 5_000 ether);
        assertEq(token.balanceOf(address(this)), 6_000 ether, "5000 principal + 1000 reward");

        // 5 more days on the remaining 5,000: 250. Unstake 4,000 of it.
        vm.warp(block.timestamp + 5 days);
        assertEq(staking.getRewardForStakingStore(index), 250 ether, "accrual since the last payout");
        staking.unstakePrincipal(index, 4_000 ether);
        assertEq(token.balanceOf(address(this)), 6_000 ether + 4_250 ether, "4000 principal + 250 reward");

        // 1 more day on the last 1,000: 10. Then the rest; a same-day call pays 0 and does not revert.
        vm.warp(block.timestamp + 1 days);
        staking.unstakePrincipal(index, 500 ether);
        staking.unstakePrincipal(index, 500 ether);
        assertEq(staking.principalOf(index), 0, "principal fully returned");
        assertEq(token.balanceOf(address(this)), 11_000 ether + 250 ether + 10 ether, "all principal and rewards");
        assertEq(staking.getRewardForStakingStore(index), 0, "nothing left to accrue");
    }
}
