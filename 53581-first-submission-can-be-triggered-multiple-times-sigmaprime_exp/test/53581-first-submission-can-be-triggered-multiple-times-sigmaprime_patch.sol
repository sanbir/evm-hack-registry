// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenHopper.pressButton
// records firstDone on the cutoff branch even when trackFirst is false, so the
// catch-up can be paid only once. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/53581-first-submission-can-be-triggered-multiple-times-sigmaprime.sol";

// Patch verification for finding 53581 (first submission catch-up paid on every press).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53581-first-submission-can-be-triggered-multiple-times-sigmaprime_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53581PatchTest is Test {
    address constant SINK = 0x000000000000000000000000000000000000D00d;

    function setUp() public {
        vm.warp(100);
    }

    /// Same attack, patched hopper: the second pressButton reverts, so the extra
    /// catch-up is never paid and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        TokenHopper hopper = e.hopper();

        vm.expectRevert(bytes("already submitted"));
        e.run();

        assertEq(hopper.presses(), 0, "run rolled back");
        assertEq(hopper.paid(), 0, "nothing paid");
        assertEq(token.balanceOf(SINK), 0, "sink empty");
        assertEq(token.balanceOf(address(e)), 0, "keeper got nothing");
        assertEq(token.balanceOf(address(hopper)), 0, "mint rolled back");
        assertFalse(hopper.firstDone(), "firstDone unset after revert");
    }

    /// An honest keeper still gets the one-time catch-up, a second press before
    /// the cutoff reverts, and a later press after the cutoff pays one interval.
    function test_patched_catchUpOnceThenWeeklyPress() public {
        Token token = new Token();
        RewardAllStakersActionGenerator generator = new RewardAllStakersActionGenerator(50e18);
        TokenHopper hopper = new TokenHopper(token, generator, address(this), false);
        token.mint(address(hopper), 400e18);

        hopper.pressButton();
        assertEq(hopper.paid(), 100e18, "one catch-up");
        assertEq(hopper.presses(), 1, "first press landed");
        assertTrue(hopper.firstDone(), "catch-up recorded");
        assertEq(token.balanceOf(address(this)), 100e18, "keeper received 100");

        vm.expectRevert(bytes("already submitted"));
        hopper.pressButton();
        assertEq(hopper.presses(), 1, "second press did not land");
        assertEq(token.balanceOf(address(this)), 100e18, "no extra EIGEN");

        vm.warp(generator.firstSubmissionTriggerCutoff() + 1);
        hopper.pressButton();
        assertEq(hopper.paid(), 150e18, "weekly interval after cutoff");
        assertEq(hopper.presses(), 2, "post-cutoff press landed");
        assertEq(token.balanceOf(address(this)), 150e18, "keeper received weekly 50");
        (uint256 amt, bool firstBranch) = generator.generateHopperActions();
        assertFalse(firstBranch, "cutoff has passed");
        assertEq(amt, 50e18, "one interval");
    }
}
