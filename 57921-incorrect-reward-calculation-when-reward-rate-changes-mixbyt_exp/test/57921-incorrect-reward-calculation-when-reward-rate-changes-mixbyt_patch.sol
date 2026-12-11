// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DIAWhitelistedStaking keeps a
// reward accumulator (the sum of the daily rates in force), brings it up to date before the
// rate changes, snapshots it per stake and pays (accumulator growth * principal) / 10000,
// the fix DIA shipped in lumina-staking commit a29131c. Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt.sol";

// Patch verification for finding 57921 (MixBytes, DIA Lumina Staking, High 4).
// The control (the live rate overpays the old window on the original code) is the PoC's
// own test, test/57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt_exp.sol.
//
// Run offline: cd 57921-incorrect-reward-calculation-when-reward-rate-changes-mixbyt_exp && forge test --offline -vv
contract Finding57921PatchTest is Test {
    /// Same attack, patched staking: the 10-day window is priced at the rate in force (100),
    /// so the quote is 1,000, not 10,000. run()'s own check that the live rate quoted 10,000
    /// reverts and the whole run is rolled back: the pool keeps its 10,000 WDIA.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIAWhitelistedStaking staking = e.staking();
        assertEq(token.balanceOf(address(staking)), 10_000 ether, "setup: pool funded with 10000");
        assertEq(staking.rewardRatePerDay(), 1_000, "setup: live rate is the new 1000");
        assertEq(staking.rewardAccumulator(), 100 * 10, "setup: 10 days at 100 are in the accumulator");

        vm.expectRevert(bytes("live rate quotes 10000"));
        e.run();

        assertEq(token.balanceOf(address(staking)), 10_000 ether, "pool keeps all 10000");
        assertEq(token.balanceOf(address(e)), 0, "staker got nothing out of the reverted run");
        assertEq(e.received(), 0, "no unstake recorded");

        // The same quote outside the reverted run: the window is worth what it earned.
        uint256 index = staking.openStake(10_000 ether);
        assertEq(staking.getRewardForStakingStore(index), 1_000 ether, "quote is 10 days at 100");
    }

    /// Honest staker after a rate increase: unstake pays exactly what the window earned
    /// (1,000) and the other 9,000 stays in the pool for other stakers.
    function test_patched_unstakePaysTheRateInForce() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking staking = new DIAWhitelistedStaking(token, 1_000, 100);
        token.mint(address(staking), 10_000 ether);
        uint256 index = staking.openStake(10_000 ether);
        assertEq(staking.unstake(index), 1_000 ether, "paid 10 days at 100");
        assertEq(token.balanceOf(address(this)), 1_000 ether, "staker received 1000");
        assertEq(token.balanceOf(address(staking)), 9_000 ether, "9000 stays in the pool");
    }

    /// A rate decrease no longer underpays the window, and an unchanged rate pays as before.
    function test_patched_rateDecreaseAndUnchangedRate() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking down = new DIAWhitelistedStaking(token, 100, 1_000);
        token.mint(address(down), 10_000 ether);
        uint256 i = down.openStake(10_000 ether);
        assertEq(down.rewardRatePerDay(), 100, "live rate is the lower 100");
        assertEq(down.unstake(i), 10_000 ether, "10 days at 1000, not repriced at 100");

        DIAWhitelistedStaking flat = new DIAWhitelistedStaking(token, 100, 100);
        token.mint(address(flat), 1_000 ether);
        uint256 j = flat.openStake(10_000 ether);
        assertEq(flat.getRewardForStakingStore(j), 1_000 ether, "no rate change: 10 days at 100");
        assertEq(flat.unstake(j), 1_000 ether, "paid 1000");
        assertEq(token.balanceOf(address(this)), 11_000 ether, "staker received both rewards");
    }
}
