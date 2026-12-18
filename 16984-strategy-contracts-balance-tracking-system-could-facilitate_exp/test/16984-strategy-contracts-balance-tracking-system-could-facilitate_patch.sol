// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Strategy.setRewardsToken() rejects
// the base token, Trail of Bits' short-term recommendation for TOB-YP2-010. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/16984-strategy-contracts-balance-tracking-system-could-facilitate.sol";

// Patch verification for finding 16984 (Yield V2 Strategy: base token used as the reward token
// inflates burnForBase). The control (the attack succeeds on the original code) is the PoC's own
// test, test/16984-strategy-contracts-balance-tracking-system-could-facilitate_exp.sol.
//
// Run offline: forge test --offline -vv
contract StrategyRewardAliasPatchTest is Test {
    /// Same attack, patched Strategy: configuring the base token as the reward token reverts, so
    /// reward funding can never be mixed into the base balance that burnForBase pro-rates.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.recordLogs();
        vm.expectRevert(bytes("rewards token is base"));
        exploit.run();

        // The whole run is rolled back: no Proof event, no payout of 150 for 100 strategy tokens.
        assertEq(vm.getRecordedLogs().length, 0, "no Proof event");

        // The alias is rejected directly as well, and the setter stays unset after the failure.
        RewardToken base = new RewardToken();
        Strategy strategy = new Strategy(base);
        vm.expectRevert(bytes("rewards token is base"));
        strategy.setRewardsToken(base);
        assertEq(address(strategy.rewardsToken()), address(0), "rewards token still unset");
    }

    /// The Strategy still works with a distinct reward token: the setter accepts it once, reward
    /// funding sits in that token, and burning 100 strategy tokens pays exactly the 100 principal.
    function test_patched_distinctRewardTokenAndBurnStillWork() public {
        RewardToken base = new RewardToken();
        RewardToken rewards = new RewardToken();
        Strategy strategy = new Strategy(base);

        strategy.setRewardsToken(rewards);
        assertEq(address(strategy.rewardsToken()), address(rewards), "reward token set");
        vm.expectRevert(bytes("already set"));
        strategy.setRewardsToken(rewards);

        strategy.seed(100, 0); // 100 base principal, 100 strategy tokens
        rewards.mint(address(strategy), 50); // reward funding in the reward token

        address user = address(0xBEEF);
        uint256 paid = strategy.burnForBase(user);
        assertEq(paid, 100, "withdrawal = principal");
        assertEq(base.balanceOf(user), 100, "user got 100 base");
        assertEq(base.balanceOf(address(strategy)), 0, "no base left behind");
        assertEq(rewards.balanceOf(address(strategy)), 50, "reward funding untouched");
        assertEq(strategy.strategyBalance(address(this)), 0, "strategy tokens burnt");
    }
}
