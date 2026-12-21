// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): paid is
// (REWARD_PER_DAY * elapsedSeconds) / 1 days, the seconds formula the verified
// Arkouda shipped. Everything else in run() is the vulnerable file, including
// the checks that the payout was the truncated 3 ARK.
import "../patch/src/test/56425-rewards-calculation-is-done-by-counting-number-of-days-since.sol";

// Patch verification for finding 56425 (getPendingReward counts whole days).
// The control (1.5 days mint 3 ARK on the original code) is the PoC's own test,
// test/56425-rewards-calculation-is-done-by-counting-number-of-days-since_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56425PatchTest is Test {
    uint256 internal constant LAST_TRANSFER = 1_700_000_000;
    uint256 internal constant BLOCK_TIME = 1_700_129_600;

    /// Same run, patched calculator: 1.5 days mint 4.5 ARK, so the run's check
    /// that it paid the truncated 3 ARK fails and the shortfall is rolled back.
    function test_patched_exploitBlocked() public {
        vm.warp(BLOCK_TIME);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("paid"));
        e.run();

        assertEq(e.balanceOf(address(this)), 0, "mint rolled back");
        assertEq(e.paid(), 0, "paid rolled back");
        assertEq(e.shortfall(), 0, "shortfall rolled back");

        // The same 1.5-day hold, claimed without the PoC checks, pays 4.5 ARK.
        e.claim();
        assertEq(e.elapsedSeconds(), 129_600, "elapsed");
        assertEq(e.paid(), 4.5 ether, "seconds payout");
        assertEq(e.fair(), 4.5 ether, "fair");
        assertEq(e.shortfall(), 0, "no shortfall");
        assertEq(e.balanceOf(address(this)), 4.5 ether, "holder minted 4.5");
        console2.log("patched claim paid", e.paid());
        console2.log("patched holder balance", e.balanceOf(address(this)));
    }

    /// Honest claims pay the daily tier for every elapsed second: a half day,
    /// one exact day, 1.5 days, and two days.
    function test_patched_claimPaysElapsedSeconds() public {
        Exploit half = new Exploit();
        vm.warp(LAST_TRANSFER + 12 hours);
        half.claim();
        assertEq(half.paid(), 1.5 ether, "half day");
        assertEq(half.balanceOf(address(this)), 1.5 ether, "half day mint");

        Exploit oneDay = new Exploit();
        vm.warp(LAST_TRANSFER + 1 days);
        oneDay.claim();
        assertEq(oneDay.daysHeld(), 1, "one completed day");
        assertEq(oneDay.paid(), 3 ether, "one day");
        assertEq(oneDay.balanceOf(address(this)), 3 ether, "one day mint");

        Exploit dayAndHalf = new Exploit();
        vm.warp(BLOCK_TIME);
        dayAndHalf.claim();
        assertEq(dayAndHalf.elapsedSeconds(), 129_600, "1.5 days elapsed");
        assertEq(dayAndHalf.paid(), 4.5 ether, "1.5 days");
        assertEq(dayAndHalf.balanceOf(address(this)), 4.5 ether, "1.5 days mint");

        Exploit twoDays = new Exploit();
        vm.warp(LAST_TRANSFER + 2 days);
        twoDays.claim();
        assertEq(twoDays.paid(), 6 ether, "two days");
        assertEq(twoDays.balanceOf(address(this)), 6 ether, "two days mint");
        assertEq(twoDays.shortfall(), 0, "no shortfall");
    }
}
