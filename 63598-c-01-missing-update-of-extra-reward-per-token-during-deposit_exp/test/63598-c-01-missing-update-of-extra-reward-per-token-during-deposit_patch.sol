// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StrategyWrapper.deposit calls
// _updateExtraRewardState(rewardTokens) before it checkpoints rewardPerTokenPaid, the fix
// StakeDAO shipped for Pashov finding C-01. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit.sol";

// Patch verification for finding 63598 (extra reward index not updated on deposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit_exp.sol.
//
// Run offline: forge test --offline -vv
contract StakeDAOExtraRewardPatchTest is Test {
    address internal constant FIRST = address(0xF1);
    address internal constant SECOND = address(0xF2);

    /// Same attack, patched wrapper: the second deposit first folds the 1e20 already in the
    /// vault into the index, so the flash depositor earns nothing and the run's own check
    /// that it stole the majority reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 rewardTok = e.rewardTok();
        StrategyWrapper wrapper = e.wrapper();

        vm.expectRevert(bytes("second stole majority"));
        e.run();

        // The run was rolled back: nobody was paid, the wrapper holds no stake.
        assertEq(rewardTok.balanceOf(SECOND), 0, "second got nothing");
        assertEq(rewardTok.balanceOf(FIRST), 0, "rolled back");
        assertEq(wrapper.totalSupply(), 0, "no stake left");

        // Replay the same steps outside the run's final require: the first staker gets
        // the full 1e20, the flash depositor 0.
        MockERC20 stakeTok = e.stakeTok();
        RewardVault vault = e.vault();
        stakeTok.mint(address(this), 1e18 + 100_000e18);
        stakeTok.approve(address(wrapper), type(uint256).max);
        wrapper.deposit(1e18, FIRST);

        rewardTok.mint(address(this), 1e20);
        rewardTok.approve(address(vault), 1e20);
        vault.depositRewards(address(rewardTok), 1e20);

        wrapper.deposit(100_000e18, SECOND);
        assertEq(wrapper.extraRewardPerToken(address(rewardTok)), 1e20, "index updated on deposit");
        wrapper.withdraw(100_000e18, SECOND);
        wrapper.claimExtraRewards(SECOND);
        wrapper.claimExtraRewards(FIRST);

        assertEq(rewardTok.balanceOf(SECOND), 0, "flash depositor earns nothing");
        assertEq(rewardTok.balanceOf(FIRST), 1e20, "first staker gets all 1e20");
        assertEq(vault.rewardBalance(address(rewardTok)), 0, "vault fully paid out");
        console2.log("patched: first staker got", rewardTok.balanceOf(FIRST));
        console2.log("patched: second depositor got", rewardTok.balanceOf(SECOND));
    }

    /// The patched wrapper still splits rewards by stake over time: rewards funded before a
    /// deposit stay with the existing staker, rewards funded after are shared pro rata.
    function test_patched_rewardsSplitByStakeOverTime() public {
        MockERC20 stakeTok = new MockERC20("Stake", "STK");
        MockERC20 rewardTok = new MockERC20("WETH", "WETH");
        RewardVault vault = new RewardVault(stakeTok);
        vault.addRewardToken(address(rewardTok));
        StrategyWrapper wrapper = new StrategyWrapper(vault);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        stakeTok.mint(address(this), 4e18);
        stakeTok.approve(address(wrapper), type(uint256).max);
        rewardTok.mint(address(this), 140e18);
        rewardTok.approve(address(vault), 140e18);

        // Alice stakes alone, 100e18 of rewards arrive.
        wrapper.deposit(1e18, alice);
        vault.depositRewards(address(rewardTok), 100e18);

        // Bob joins with 3x Alice's stake, then 40e18 more arrive.
        wrapper.deposit(3e18, bob);
        vault.depositRewards(address(rewardTok), 40e18);

        wrapper.claimExtraRewards(bob);
        wrapper.claimExtraRewards(alice);
        assertEq(rewardTok.balanceOf(alice), 110e18, "alice: all of the first 100 + 1/4 of 40");
        assertEq(rewardTok.balanceOf(bob), 30e18, "bob: 3/4 of the 40 funded after he joined");
        assertEq(vault.rewardBalance(address(rewardTok)), 0, "everything paid out");

        // Withdrawals still return the stake.
        wrapper.withdraw(3e18, bob);
        wrapper.withdraw(1e18, alice);
        assertEq(stakeTok.balanceOf(bob), 3e18, "bob stake back");
        assertEq(stakeTok.balanceOf(alice), 1e18, "alice stake back");
        assertEq(wrapper.totalSupply(), 0, "wrapper empty");
    }
}
