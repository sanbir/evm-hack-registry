// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DIAWhitelistedStaking.unstake and
// unstakePrincipal pay getRewardForStakingStore(i), the reward of the window that started at the
// last claim, and keep paidOutReward only as a running total, as MixBytes recommended and DIA
// shipped in lumina-staking commit 55c624a. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri.sol";

// Patch verification for finding 57913 (paidOutReward subtraction makes unstakePrincipal revert).
// The control (unstakePrincipal reverts and 10,000 WDIA stays locked on the original code) is
// the PoC's own test, test/57913-paidoutreward-subtraction-may-lead-to-unstake-and-unstakepri_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57913PatchTest is Test {
    uint256 internal constant PRINCIPAL = 10_000 ether;
    uint256 internal constant FIRST_REWARD = 1_000 ether;

    /// Same run, patched staking: the second call no longer reverts, so the exploit's check that
    /// it did fails and the run is rolled back. Replaying the same steps from this test shows the
    /// principal now comes back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIAWhitelistedStaking staking = e.staking();

        vm.expectRevert(bytes("unstakePrincipal reverts"));
        e.run();

        // Rolled back: nothing is locked in the staking contract.
        assertEq(token.balanceOf(address(staking)), 0, "nothing locked after the rolled-back run");

        // The same sequence the exploit runs: fund 11,000, stake 10,000 for 10 days, claim,
        // request again in the same block, withdraw the principal.
        token.mint(address(this), PRINCIPAL + FIRST_REWARD);
        token.transfer(address(staking), PRINCIPAL + FIRST_REWARD);
        uint256 index = staking.openStake(PRINCIPAL);
        staking.unstake(index);
        assertEq(staking.paidOutOf(index), FIRST_REWARD, "first claim paid 1000");
        assertEq(staking.rewardOf(index), 0, "reward zeroed");
        assertEq(token.balanceOf(address(this)), FIRST_REWARD, "user holds the first reward");

        staking.requestUnstake(index);
        staking.unstakePrincipal(index); // reverted with 0 - 1000 on the original code

        assertEq(staking.principalOf(index), 0, "principal cleared");
        assertEq(token.balanceOf(address(staking)), 0, "nothing locked");
        assertEq(token.balanceOf(address(this)), PRINCIPAL + FIRST_REWARD, "principal and reward returned");
        assertEq(staking.paidOutOf(index), FIRST_REWARD, "no reward paid twice");
        console2.log("patched: user balance after unstakePrincipal", token.balanceOf(address(this)));
        console2.log("patched: left in staking", token.balanceOf(address(staking)));
    }

    /// Rewards are still paid exactly once per day of staking across several claims:
    /// 10 days, an immediate empty claim, 5 more days, then 3 more days with the principal.
    function test_patched_rewardsPaidOncePerWindow() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking staking = new DIAWhitelistedStaking(token, 100);
        token.mint(address(staking), PRINCIPAL + 1_800 ether);
        uint256 index = staking.openStake(PRINCIPAL); // start 1, request 1 + 10 days

        vm.warp(1 + 10 days);
        staking.unstake(index);
        assertEq(token.balanceOf(address(this)), 1_000 ether, "10 days at 1%");

        staking.unstake(index); // same block: nothing accrued, nothing paid, no revert
        assertEq(token.balanceOf(address(this)), 1_000 ether, "empty claim pays 0");

        vm.warp(block.timestamp + 5 days);
        staking.unstake(index);
        assertEq(token.balanceOf(address(this)), 1_500 ether, "5 more days");
        assertEq(staking.paidOutOf(index), 1_500 ether, "running total");

        vm.warp(block.timestamp + 3 days);
        staking.requestUnstake(index);
        staking.unstakePrincipal(index);
        assertEq(token.balanceOf(address(this)), PRINCIPAL + 1_800 ether, "principal + 3 more days");
        assertEq(staking.paidOutOf(index), 1_800 ether, "18 days paid once");
        assertEq(token.balanceOf(address(staking)), 0, "contract emptied exactly");
    }

    /// unstakePrincipal without an earlier claim still pays the principal plus the whole reward.
    function test_patched_principalWithoutPriorClaim() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking staking = new DIAWhitelistedStaking(token, 100);
        token.mint(address(staking), PRINCIPAL + FIRST_REWARD);
        uint256 index = staking.openStake(PRINCIPAL);

        staking.unstakePrincipal(index);
        assertEq(token.balanceOf(address(this)), PRINCIPAL + FIRST_REWARD, "10,000 + 10 days of reward");
        assertEq(staking.paidOutOf(index), FIRST_REWARD, "reward recorded");
        assertEq(token.balanceOf(address(staking)), 0, "nothing left");
    }
}
