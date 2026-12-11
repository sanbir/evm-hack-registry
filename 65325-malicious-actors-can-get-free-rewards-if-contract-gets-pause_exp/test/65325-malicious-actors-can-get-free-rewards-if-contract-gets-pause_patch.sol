// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakeManager.leave() no longer
// reverts while the manager is paused, the fix StatusL2 shipped in commit d813449 (it removed
// `whenNotPaused` from StakeManager.leave()). Everything else, including the verbatim
// StakeVault.leave() with its try/catch and the Exploit, is byte-for-byte the vulnerable file.
import "../patch/src/test/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause.sol";

// Patch verification for finding 65325 (free rewards after leaving a paused StakeManager).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause_exp.sol.
//
// Run offline: forge test --offline -vv
contract FreeRewardsOnPausePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant ALICE = 0x3333333333333333333333333333333333333333;

    uint256 internal constant STAKE_AMOUNT = 1000 ether;
    uint256 internal constant REWARD_POOL = 1000 ether;
    uint256 internal constant REWARD_ON_STAKE = 50 ether; // 5% of a live 1000 stake

    /// Same attack, patched manager: leave() succeeds while paused and clears the stake, so
    /// the follow-up redeemRewards() pays nothing and Exploit.run() fails its own
    /// `require(attackerRewardStolen > 0, "no free rewards")`.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("no free rewards"));
        e.run();
        assertEq(e.attackerRewardStolen(), 0, "run() left no stolen rewards");

        // The same steps without run()'s final asserts, to measure the state they leave.
        (StakeVault vault, StakeManager manager, MiniToken staking, MiniToken reward) = _deploy();
        _stake(vault, staking, STAKE_AMOUNT, 0);
        manager.pause();
        vault.leave(ATTACKER);

        // No phantom stake: the manager cleared the vault's stake although it is paused.
        assertEq(manager.staked(address(vault)), 0, "stake cleared on a paused leave");
        assertEq(staking.balanceOf(ATTACKER), STAKE_AMOUNT, "owner got only their own principal back");

        uint256 paid = manager.redeemRewards(address(vault), ATTACKER);
        assertEq(paid, 0, "no rewards for a vault that left");
        assertEq(reward.balanceOf(ATTACKER), 0, "attacker holds no reward tokens");
        assertEq(reward.balanceOf(address(manager)), REWARD_POOL, "reward pool intact");
    }

    /// Honest staking still works: a live stake earns its 5% reward, and leave() (not paused)
    /// clears the stake and returns the principal, after which nothing more is paid.
    function test_patched_stakeEarnsAndLeaveStillWorks() public {
        (StakeVault vault, StakeManager manager, MiniToken staking, MiniToken reward) = _deploy();
        _stake(vault, staking, STAKE_AMOUNT, 0);
        assertEq(manager.staked(address(vault)), STAKE_AMOUNT, "stake registered");

        assertEq(manager.redeemRewards(address(vault), ALICE), REWARD_ON_STAKE, "live stake earns 50");
        assertEq(reward.balanceOf(ALICE), REWARD_ON_STAKE, "reward paid to the staker");

        vault.leave(ALICE);
        assertEq(manager.staked(address(vault)), 0, "stake cleared");
        assertEq(staking.balanceOf(ALICE), STAKE_AMOUNT, "principal returned");
        assertEq(manager.redeemRewards(address(vault), ALICE), 0, "nothing after leaving");
        assertEq(reward.balanceOf(address(manager)), REWARD_POOL - REWARD_ON_STAKE, "only the earned reward left the pool");
    }

    /// A paused manager no longer traps honest users, and the vault's lock still holds: leaving
    /// a locked vault while paused clears the stake but keeps the tokens in the vault.
    function test_patched_pausedLeaveRespectsLock() public {
        (StakeVault vault, StakeManager manager, MiniToken staking,) = _deploy();
        _stake(vault, staking, STAKE_AMOUNT, 1 days);
        manager.pause();

        vault.leave(ALICE);
        assertTrue(vault.hasLeft(), "vault marked as left");
        assertEq(manager.staked(address(vault)), 0, "stake cleared while paused");
        assertEq(staking.balanceOf(address(vault)), STAKE_AMOUNT, "locked principal stays in the vault");
        assertEq(staking.balanceOf(ALICE), 0, "nothing sent before the lock ends");
        assertEq(vault.depositedBalance(), STAKE_AMOUNT, "deposited balance unchanged while locked");
    }

    // ---- helpers ----

    function _deploy()
        internal
        returns (StakeVault vault, StakeManager manager, MiniToken staking, MiniToken reward)
    {
        staking = new MiniToken("Staking", "STK");
        reward = new MiniToken("Reward", "STOLEN-REWARD");
        manager = new StakeManager(IERC20(address(staking)), IERC20(address(reward)), address(this));
        vault = new StakeVault(address(this), IStakeManager(address(manager)), IERC20(address(staking)));
        reward.mint(address(manager), REWARD_POOL);
    }

    function _stake(StakeVault vault, MiniToken staking, uint256 amount, uint256 lockSeconds) internal {
        staking.mint(address(this), amount);
        staking.approve(address(vault), amount);
        vault.stake(amount, lockSeconds);
    }
}
