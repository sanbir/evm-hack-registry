// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): lastEpochClaimedStaker
// is keyed by staker and reward token, the fix Suzaku shipped in commit 43e09e6.
// RewardsFixed is unchanged. The Exploit getter call is the two-argument form
// required by the nested mapping.
import "../patch/src/test/61238-not-all-reward-token-rewards-are-claimable-cyfrin-none-suzak.sol";

// Patch verification for finding 61238 (claim cursor not keyed by reward token).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61238-not-all-reward-token-rewards-are-claimable-cyfrin-none-suzak_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61238PatchTest is Test {
    /// Same attack, patched Rewards: claiming token A no longer marks token B
    /// claimed, so the token B claim pays 1,000 and the exploit's stuck-B check
    /// reverts. The run rolls back, so 1,000 of token B is not left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token tokenA = e.tokenA();
        Token tokenB = e.tokenB();
        Rewards rewards = e.rewards();

        vm.expectRevert(bytes("token B was still claimable"));
        e.run();

        // run() rolled back: nothing minted, nothing claimed, nothing left stuck.
        assertEq(tokenA.balanceOf(address(rewards)), 0, "token A mint rolled back");
        assertEq(tokenB.balanceOf(address(rewards)), 0, "token B is not stuck");
        assertEq(tokenA.balanceOf(address(this)), 0, "caller received no token A from a completed run");
        assertEq(tokenB.balanceOf(address(this)), 0, "caller received no token B from a completed run");
        assertEq(e.stuckB(), 0, "stuckB stays 0");
        assertFalse(e.tokenBBlocked(), "token B was not recorded as blocked");
        assertEq(rewards.lastEpochClaimedStaker(address(e), address(tokenA)), 0, "A cursor rolled back");
        assertEq(rewards.lastEpochClaimedStaker(address(e), address(tokenB)), 0, "B cursor rolled back");
    }

    /// Honest staker claims both tokens for the same epoch, then a second claim
    /// of either token reverts as already claimed.
    function test_patched_claimsBothRewardTokens() public {
        Token tokenA = new Token();
        Token tokenB = new Token();
        Middleware middleware = new Middleware();
        Rewards rewards = new Rewards(middleware);
        uint256 amountA = 100 ether;
        uint256 n = 1_000 ether;

        middleware.setEpoch(2);
        tokenA.mint(address(rewards), amountA);
        tokenB.mint(address(rewards), n);
        rewards.setReward(address(tokenA), 1, address(this), amountA);
        rewards.setReward(address(tokenB), 1, address(this), n);

        rewards.claimRewards(address(tokenA), address(this));
        assertEq(rewards.lastEpochClaimedStaker(address(this), address(tokenA)), 1, "A cursor is 1");
        assertEq(rewards.lastEpochClaimedStaker(address(this), address(tokenB)), 0, "B cursor is untouched");
        assertEq(tokenA.balanceOf(address(this)), amountA, "token A paid");

        rewards.claimRewards(address(tokenB), address(this));
        assertEq(rewards.lastEpochClaimedStaker(address(this), address(tokenB)), 1, "B cursor is 1");
        assertEq(tokenB.balanceOf(address(this)), n, "token B paid");
        assertEq(tokenB.balanceOf(address(rewards)), 0, "no token B left behind");
        assertEq(tokenA.balanceOf(address(rewards)), 0, "no token A left behind");

        vm.expectRevert(abi.encodeWithSelector(Rewards.AlreadyClaimedForLatestEpoch.selector, address(this), uint48(1)));
        rewards.claimRewards(address(tokenA), address(this));
        vm.expectRevert(abi.encodeWithSelector(Rewards.AlreadyClaimedForLatestEpoch.selector, address(this), uint48(1)));
        rewards.claimRewards(address(tokenB), address(this));
    }
}
