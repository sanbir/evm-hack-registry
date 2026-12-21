// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// Patched Staker: _redeemRewards and setValidator call rewardCache.queueDropBoost
// before rewardCache.dropBoost. Everything else, including Exploit.run, is the
// original reproduction.
import {Exploit, Staker, RewardCache, BGT, MiniToken, LossMarker} from
    "../patch/src/test/55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss.sol";

// Patch verification for finding 55113 (H-03). The control — the same run on the
// original Staker — is test/55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55113PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = 0x00000000000000000000000000000000000b0057;
    address internal constant VALIDATOR = 0x000000000000000000000000000000000000bEEF;

    /// Same run, patched Staker: the user is paid, so Exploit.run's check that they
    /// received nothing reverts and no loss is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LossMarker marker = e.lossMarker();
        MiniToken reward = e.reward();
        BGT bgt = e.bgt();
        RewardCache cache = e.rewardCache();
        Staker staker = e.vuln();

        vm.expectRevert(bytes("user unexpectedly received reward"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no loss recorded");
        assertEq(e.userReceived(), 0, "run rolled back");
        assertEq(e.rewardStuckInCache(), 0, "nothing left stuck");
        assertEq(reward.balanceOf(address(bgt)), 0, "cache empty after revert");
        assertEq(reward.balanceOf(USER), 0, "user balance rolled back");

        // The same steps, without the run's check that the drop failed.
        reward.mint(address(this), 1000 ether);
        reward.approve(address(cache), type(uint256).max);
        cache.boost(VALIDATOR, 1000e18);
        staker.requestRedeem(USER, 1000 ether);
        staker.redeemRewards(USER);

        emit log_named_uint("user received", reward.balanceOf(USER));
        emit log_named_uint("boost left", uint256(bgt.boosts(address(cache))));
        emit log_named_uint("reward left in cache", reward.balanceOf(address(bgt)));
        emit log_named_uint("loss marker", marker.balanceOf(SINK));

        assertEq(reward.balanceOf(USER), 1000 ether, "user paid the full reward");
        assertEq(uint256(bgt.boosts(address(cache))), 0, "boost dropped");
        assertEq(reward.balanceOf(address(bgt)), 0, "reward left the cache");
        assertEq(marker.balanceOf(SINK), 0, "still no loss marker");
    }

    /// A partial redeem pays that amount, and switching validators queues and drops
    /// the remainder instead of leaving it boosted.
    function test_patched_redeemPaysUserAndSwitchDropsBoost() public {
        MiniToken reward = new MiniToken();
        BGT bgt = new BGT(reward);
        RewardCache cache = new RewardCache(bgt, reward);
        Staker staker = new Staker(cache, reward, VALIDATOR);
        address next = address(0xCAFE);

        reward.mint(address(this), 1000 ether);
        reward.approve(address(cache), type(uint256).max);
        cache.boost(VALIDATOR, 1000e18);
        assertEq(uint256(bgt.boosts(address(cache))), 1000 ether, "boost recorded");

        staker.requestRedeem(USER, 400 ether);
        staker.redeemRewards(USER);
        assertEq(reward.balanceOf(USER), 400 ether, "partial redeem paid");
        assertEq(uint256(bgt.boosts(address(cache))), 600 ether, "remainder still boosted");
        assertEq(reward.balanceOf(address(bgt)), 600 ether, "remainder still escrowed");
        assertEq(staker.pendingRedemption(USER), 0, "redemption cleared");

        staker.setValidator(next);
        assertEq(staker.validator(), next, "validator switched");
        assertEq(uint256(bgt.boosts(address(cache))), 0, "old boost dropped");
        assertEq(reward.balanceOf(address(bgt)), 0, "cache emptied");
        assertEq(reward.balanceOf(address(staker)), 600 ether, "remainder delivered to the staker");
        assertEq(reward.balanceOf(USER), 400 ether, "user keeps the partial redeem");
        assertFalse(cache.dropBoost(VALIDATOR, 600e18), "queue consumed; a second drop does nothing");

        emit log_named_uint("user paid", reward.balanceOf(USER));
        emit log_named_uint("staker holds", reward.balanceOf(address(staker)));
    }
}
