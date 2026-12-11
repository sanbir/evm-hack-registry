// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Goat.earningReinvest calls
// earningWithdraw first and only then reads and reduces maxEarning, as the Cantina
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/40666-when-stake-eth-in-earningreinvest-the-reduction-of-maxearnin.sol";

// Patch verification for finding 40666 (earningReinvest's maxEarning cut is overwritten).
// The control (the cut is overwritten on the original code) is the PoC's own test,
// test/40666-when-stake-eth-in-earningreinvest-the-reduction-of-maxearnin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40666PatchTest is Test {
    /// Same run, patched Goat: the cut is applied after shareCommission, so the stored cap
    /// is 90, not 1090. The exploit's check that the cut did not stick fails and the run
    /// is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Goat goat = e.goat();
        Earning earning = e.earning();
        CapToken cap = e.cap();

        vm.expectRevert(bytes("reduction did not stick"));
        e.run();

        // Rolled back: nothing credited, no cap stored for the exploit.
        assertEq(earning.maxEarningOf(address(e)), 0, "no cap stored");
        assertEq(cap.balanceOf(address(e)), 0, "no cap balance");
        assertEq(e.brokenCap(), 0, "no broken cap recorded");

        // The same seed and the same reinvest (1000 at max duration), done directly:
        // the cut now sticks and the cap is the post-commission 1090 minus 1000.
        goat.seed(address(this));
        goat.earningReinvest(true, payable(address(0xB0B)), e.DURATION(), e.AMOUNT(), 0, 0);
        assertEq(earning.sharedA(address(this)), 1090, "same credited earning");
        assertEq(earning.maxEarningOf(address(this)), 90, "cap reduced to 90");
        assertEq(cap.balanceOf(address(this)), 90, "cap token mirrors 90");
        console2.log("patched credited", earning.sharedA(address(this)));
        console2.log("patched maxEarning", earning.maxEarningOf(address(this)));
    }

    /// Honest flows still work on the patched Goat: the cut scales with the duration share,
    /// a duration above the maximum is clamped, and a non-ETH reinvest leaves the cap to
    /// withdraw alone. The result equals the audit's withdraw-then-reduce control.
    function test_patched_reinvestCutsCapByDurationShare() public {
        Goat goat = new Goat();
        Earning earning = goat.earning();

        // Half of maxDuration: cut 1000 * 50 / 100 = 500 from the post-commission 1090.
        address half = address(0xA1);
        goat.seed(half);
        vm.prank(half);
        goat.earningReinvest(true, payable(address(0xB0B)), 50, 1000, 0, 0);
        assertEq(earning.sharedA(half), 1090, "commission credited once");
        assertEq(earning.maxEarningOf(half), 590, "1090 - 500");
        assertEq(earning.cap().balanceOf(half), 590, "cap token mirrors 590");

        // Duration above maxDuration is clamped to 100: full cut of 1000.
        address longer = address(0xA2);
        goat.seed(longer);
        vm.prank(longer);
        goat.earningReinvest(true, payable(address(0xB0B)), 300, 1000, 0, 0);
        assertEq(earning.maxEarningOf(longer), 90, "clamped: 1090 - 1000");

        // Same numbers as the PoC's fixed-order control function.
        address control = address(0xA3);
        goat.seed(control);
        vm.prank(control);
        goat.earningReinvestFixed(true, payable(address(0xB0B)), 300, 1000, 0, 0);
        assertEq(earning.maxEarningOf(control), earning.maxEarningOf(longer), "matches control");

        // Non-ETH reinvest: no cut, withdraw raises the cap to sharedA as before.
        address dct = address(0xA4);
        goat.seed(dct);
        vm.prank(dct);
        goat.earningReinvest(false, payable(address(0xB0B)), 100, 1000, 0, 0);
        assertEq(earning.maxEarningOf(dct), 1090, "no cut on the non-ETH path");
    }
}
