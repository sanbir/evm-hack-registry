// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): initializeValidatorStakeUpdate
// stores the new stake in pendingStake and writes nodeStakeCache only in completeStakeUpdate,
// as Suzaku shipped in suzaku-core commit 5157351. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61236-immediate-stake-cache-updates-enable-reward-distribution-wit.sol";

// Patch verification for finding 61236 (stake cache written before P-Chain confirmation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61236-immediate-stake-cache-updates-enable-reward-distribution-wit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61236PatchTest is Test {
    /// Same run, patched Middleware: the epoch-2 cache stays at the confirmed 10 ether,
    /// so the exploit's check that the unconfirmed 50 ether was cached reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token reward = e.reward();
        Middleware middleware = e.middleware();
        Rewards rewards = e.rewards();

        vm.expectRevert(bytes("unconfirmed stake cached"));
        e.run();

        // The run was rolled back: no extra reward, the operator received nothing.
        assertEq(reward.balanceOf(address(this)), 0, "operator got no extra RWD");
        assertEq(e.extraPaid(), 0, "no extra recorded");
        assertEq(e.inflatedPaid(), 0, "no inflated payout recorded");
        assertEq(rewards.lastPaid(), 0, "no reward distributed");
        assertEq(reward.balanceOf(address(rewards)), 0, "mint rolled back with the revert");

        // After the same seed and request the patched cache still holds the confirmed stake.
        middleware.seedConfirmedStake(10 ether);
        middleware.initializeValidatorStakeUpdate(50 ether);
        assertEq(middleware.nodeStakeCache(2, middleware.validationID()), 10 ether, "cache stays confirmed");
        assertEq(middleware.pendingStake(middleware.validationID()), 50 ether, "new stake is pending");
        assertTrue(middleware.nodePendingUpdate(middleware.validationID()), "update still pending");
    }

    /// An honest operator can still raise stake: the cache stays confirmed until
    /// completeStakeUpdate, then the next epoch uses the new stake.
    function test_patched_rewardUsesConfirmedStakeUntilComplete() public {
        Token reward = new Token();
        Middleware middleware = new Middleware();
        Rewards rewards = new Rewards(IStakeMiddleware(address(middleware)), reward);
        reward.mint(address(rewards), 6 ether);

        middleware.seedConfirmedStake(10 ether);
        middleware.initializeValidatorStakeUpdate(50 ether);
        assertEq(middleware.nodeStakeCache(2, middleware.validationID()), 10 ether, "cache stays confirmed");
        assertTrue(middleware.nodePendingUpdate(middleware.validationID()), "update still pending");

        middleware.setEpoch(2);
        uint256 paidPending = rewards.distributeOperatorReward(address(this), address(this));
        assertEq(paidPending, 1 ether, "pending update pays the confirmed stake only");
        assertEq(reward.balanceOf(address(this)), 1 ether, "no extra reward before confirmation");

        middleware.completeStakeUpdate();
        assertEq(middleware.nodeStakeCache(2, middleware.validationID()), 10 ether, "epoch 2 was not rewritten");
        assertEq(middleware.nodeStakeCache(3, middleware.validationID()), 50 ether, "new stake lands only after confirm");
        assertFalse(middleware.nodePendingUpdate(middleware.validationID()), "pending cleared on confirm");
        assertEq(middleware.pendingStake(middleware.validationID()), 0, "pending stake cleared");

        middleware.setEpoch(3);
        uint256 paidConfirmed = rewards.distributeOperatorReward(address(this), address(this));
        assertEq(paidConfirmed, 5 ether, "confirmed 50 ether pays 5 RWD");
        assertEq(reward.balanceOf(address(this)), 6 ether, "1 RWD then 5 RWD");
    }
}
