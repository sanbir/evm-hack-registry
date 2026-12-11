// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateRewardRatePerDay
// caches the rate that was in force, then accrues oldRewardRate * daysElapsed with no
// division by 10000, the fix DIA shipped in lumina-staking commit 9a71822. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate.sol";

// Patch verification for finding 57924 (DIARewardsDistribution.updateRewardRatePerDay).
// The control (the staker is paid 20 instead of 100000 on the original code) is the
// PoC's own test, test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57924PatchTest is Test {
    function setUp() public {
        vm.warp(8_640_001);
    }

    /// Same run, patched distributor: the rate update accrues 1000 * 100 = 100000, so the
    /// exploit's check that the accumulator is the collapsed 20 fails. The run is rolled
    /// back; re-running the same steps pays the staker the full 100000 WDIA.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIARewardsDistribution dist = e.dist();
        assertEq(dist.rewardAccumulator(), 0, "setup: accumulator 0");
        assertEq(token.balanceOf(address(dist)), 100_000 ether, "setup: distributor funded");

        vm.expectRevert(bytes("accumulator is 20"));
        e.run();

        // Rolled back: nothing accrued, nothing paid, the 20-instead-of-100000 underpayment never happened.
        assertEq(e.accrued(), 0, "no collapsed accrual stored");
        assertEq(e.received(), 0, "no short payment");
        assertEq(token.balanceOf(address(e)), 0, "staker not shortchanged");
        assertEq(dist.rewardAccumulator(), 0, "accumulator untouched");

        // The same steps outside the exploit's checks: the accrual is the fair 100000 and
        // the claim pays all of it. Only the distributor's owner (the Exploit) can set the
        // rate, so drive it from the Exploit's address.
        vm.prank(address(e));
        dist.updateRewardRatePerDay(2_000);
        assertEq(dist.rewardAccumulator(), 100_000, "old rate 1000 * 100 days");
        assertEq(dist.rewardRatePerDay(), 2_000, "new rate stored");
        vm.prank(address(e));
        uint256 paid = dist.claim();
        assertEq(paid, 100_000 ether, "10000 principal paid 100000");
        assertEq(token.balanceOf(address(e)), 100_000 ether, "staker received it");
        assertEq(token.balanceOf(address(dist)), 0, "nothing stranded");
        console2.log("patched accumulator delta", dist.rewardAccumulator());
        console2.log("patched payout (WDIA)", paid / 1 ether);
    }

    /// Each period is priced at the rate that was in force during it: 100 days at 1000,
    /// then 50 days at 2000, then a claim of the remainder. Partial claims add up to the
    /// full amount and the distributor ends empty.
    function test_patched_eachPeriodAccruesAtItsOwnRate() public {
        StakeToken token = new StakeToken();
        DIARewardsDistribution dist = new DIARewardsDistribution(token, 1_000);
        token.mint(address(dist), 200_000 ether);

        // 100 days at 1000 have elapsed (set by the constructor). Raise the rate to 2000.
        dist.updateRewardRatePerDay(2_000);
        assertEq(dist.rewardAccumulator(), 100_000, "first period at 1000");
        uint256 first = dist.claim();
        assertEq(first, 100_000 ether, "first claim");

        // 50 days at 2000, then lower the rate to 500: the 50 days are priced at 2000.
        vm.warp(block.timestamp + 50 days);
        dist.updateRewardRatePerDay(500);
        assertEq(dist.rewardAccumulator(), 200_000, "second period at 2000 adds 100000");
        assertEq(dist.rewardRatePerDay(), 500, "new rate stored");
        uint256 second = dist.claim();
        assertEq(second, 100_000 ether, "second claim");

        // Claiming again with no new accrual pays nothing.
        assertEq(dist.claim(), 0, "nothing double-paid");
        assertEq(token.balanceOf(address(this)), 200_000 ether, "total paid");
        assertEq(token.balanceOf(address(dist)), 0, "distributor empty");

        // Only the owner may still change the rate.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("owner"));
        dist.updateRewardRatePerDay(1_000);
    }
}
