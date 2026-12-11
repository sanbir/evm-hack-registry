// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SDLPoolPrimary.handleIncomingUpdate
// runs updateRewards(CONTROLLER) first, the fix Stake.Link shipped (stakedotlink/contracts
// commit dc86d4ae). The model gains the accrued-rewards ledger (userRewards) that the real
// RewardsPool keeps, so the settled amount is stored and paid out on withdrawal.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo.sol";

// Patch verification for finding 29745 (handleIncomingUpdate does not update rewards).
// The control (the reward distribution is insolvent on the original code) is the PoC's own
// test, test/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding29745PatchTest is Test {
    address internal constant CONTROLLER = address(0xCAFE);
    bytes32 internal constant REWARD_PER_TOKEN_SLOT = bytes32(uint256(2));
    bytes32 internal constant REWARD_POOL_SLOT = bytes32(uint256(3));

    /// Same run, patched pool: the incoming update settles the controller's 1000 accrued
    /// rewards before its balance doubles, so the distribution is solvent and the exploit's
    /// check that it got stuck fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SDLPoolPrimary pool = e.pool();

        vm.expectRevert(bytes("distribution should be insolvent"));
        e.run();

        // The run was rolled back; replay the same state and show the payout is solvent.
        pool.seed();
        pool.handleIncomingUpdate(0, 1000);
        assertEq(pool.effectiveBalances(CONTROLLER), 2000, "update applied");
        assertEq(pool.userRewards(CONTROLLER), 1000, "old rewards settled at the old balance");
        assertEq(pool.paid(CONTROLLER), 1, "checkpoint moved to the current rewardPerToken");

        pool.withdrawControllerRewards();
        assertEq(pool.rewardPool(), 0, "controller paid exactly the 1000 funded");
        assertEq(pool.userRewards(CONTROLLER), 0, "nothing left owed");
        console2.log("patched controller payout from a 1000 pool, pool left:", pool.rewardPool());
    }

    /// The patched pool still accounts rewards correctly across an update: the old period
    /// is paid on the old balance, the next period on the new balance, nothing is paid twice.
    function test_patched_rewardsAccrueOnBalanceInEffect() public {
        SDLPoolPrimary pool = new SDLPoolPrimary();

        // A fresh controller with nothing accrued: the update just adds weight.
        pool.handleIncomingUpdate(0, 1000);
        assertEq(pool.effectiveBalances(CONTROLLER), 1000, "fresh weight");
        assertEq(pool.userRewards(CONTROLLER), 0, "nothing to settle");
        assertEq(pool.totalEffectiveBalance(), 1000, "total");

        // Period 1: rewardPerToken 0 -> 1, 1000 funded for the controller's 1000 weight.
        vm.store(address(pool), REWARD_PER_TOKEN_SLOT, bytes32(uint256(1)));
        vm.store(address(pool), REWARD_POOL_SLOT, bytes32(uint256(1000)));

        // The update doubles the weight; period 1 is settled on the old 1000.
        pool.handleIncomingUpdate(0, 1000);
        assertEq(pool.userRewards(CONTROLLER), 1000, "period 1 on 1000 weight");

        // Period 2: rewardPerToken 1 -> 2, 2000 more funded for the new 2000 weight.
        vm.store(address(pool), REWARD_PER_TOKEN_SLOT, bytes32(uint256(2)));
        vm.store(address(pool), REWARD_POOL_SLOT, bytes32(uint256(3000)));

        pool.withdrawControllerRewards();
        assertEq(pool.rewardPool(), 0, "1000 + 2000 paid, exactly what was funded");
        assertEq(pool.paid(CONTROLLER), 2, "checkpoint");

        // A second withdrawal pays nothing.
        pool.withdrawControllerRewards();
        assertEq(pool.rewardPool(), 0, "no double payment");
    }
}
