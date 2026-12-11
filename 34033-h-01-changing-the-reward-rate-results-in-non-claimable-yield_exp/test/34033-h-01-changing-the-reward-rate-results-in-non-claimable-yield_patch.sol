// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardVault.setDailyRewardRate
// first calls distributeRewards(), so the days accrued at the old rate are paid before
// lastReward moves to today (Pashov's recommendation for veTenet H-01). distributeRewards
// becomes public so the setter can call it. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield.sol";

// Patch verification for finding 34033 (setDailyRewardRate wipes accrued yield).
// The control (500 tokens become unclaimable on the original code) is the PoC's own test,
// test/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34033PatchTest is Test {
    address internal constant VALIDATOR = 0x2222222222222222222222222222222222222222;

    /// Same run, patched vault: the rate change pays the validator the 500 accrued tokens,
    /// so the exploit's check that nothing was paid fails and the run is rolled back.
    /// Replaying the same rate change directly shows the 500 reach the validator.
    function test_patched_exploitBlocked() public {
        vm.warp(10 days);
        Exploit e = new Exploit();
        RewardVault vault = e.vault();
        RewardToken token = e.token();
        assertEq(vault.pending(), 500 ether, "setup: 5 days at 100/day accrued");

        vm.expectRevert(bytes("paid"));
        e.run();

        // The same step the exploit takes: the admin changes the rate without distributing first.
        vault.setDailyRewardRate(200 ether);
        assertEq(token.balanceOf(VALIDATOR), 500 ether, "validator paid the accrued 500");
        assertEq(vault.paid(), 500 ether, "paid booked");
        assertEq(token.balanceOf(address(vault)), 0, "nothing left stuck in the vault");
        assertEq(vault.pending(), 0, "nothing pending, nothing lost");
        assertEq(vault.dailyRewardRate(), 200 ether, "new rate stored");
        assertEq(vault.lastReward(), 10, "cursor at today");

        // The later distribution has nothing more to pay, and nothing was skipped.
        vault.distributeRewards();
        assertEq(token.balanceOf(VALIDATOR), 500 ether, "no double payment");
        console2.log("validator balance after the rate change (wei)", token.balanceOf(VALIDATOR));
    }

    /// The patched vault still works: old days are paid at the old rate, later days at the
    /// new rate, a second rate change on the same day pays nothing extra, and
    /// distributeRewards is still callable from outside.
    function test_patched_rateChangeSettlesAtOldRate() public {
        vm.warp(10 days);
        RewardToken token = new RewardToken();
        RewardVault vault = new RewardVault(token, VALIDATOR);
        token.mint(address(vault), 2000 ether);

        // 5 days at the old 100/day are paid before the rate becomes 200/day.
        vault.setDailyRewardRate(200 ether);
        assertEq(token.balanceOf(VALIDATOR), 500 ether, "old days at old rate");

        // Same day again: nothing has accrued, so nothing is paid and nothing is lost.
        vault.setDailyRewardRate(300 ether);
        assertEq(token.balanceOf(VALIDATOR), 500 ether, "same-day change pays nothing");
        assertEq(vault.dailyRewardRate(), 300 ether, "latest rate stored");

        // 3 days later at 300/day.
        vm.warp(13 days);
        assertEq(vault.pending(), 900 ether, "3 days at the new rate");
        vault.distributeRewards();
        assertEq(token.balanceOf(VALIDATOR), 1400 ether, "500 + 900");
        assertEq(vault.paid(), 1400 ether, "paid total");
        assertEq(token.balanceOf(address(vault)), 600 ether, "remainder stays in the vault");
        assertEq(vault.pending(), 0, "nothing pending after distribution");
    }
}
