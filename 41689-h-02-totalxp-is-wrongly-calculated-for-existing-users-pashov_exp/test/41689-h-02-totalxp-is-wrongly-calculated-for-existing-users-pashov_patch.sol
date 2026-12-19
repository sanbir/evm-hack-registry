// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DyadXPv2.initialize
// stores _computeXP(noteData[i]) in totalXP, the change Pashov H-02 recommends.
// DyadXPv2Fixed is unchanged. Everything else is the vulnerable file, including
// the Exploit and the assertions in run().
import "../patch/src/test/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov.sol";

// Patch verification for finding 41689 (initialize drops the elapsed XP bonus).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41689-h-02-totalxp-is-wrongly-calculated-for-existing-users-pashov_exp.sol.
//
// Run: forge test --offline -vv
contract Finding41689PatchTest is Test {
    /// Same run, patched initialize: the stored total is the fair XP, so the PoC's
    /// require(credited == LAST_XP) reverts and nothing is left unpaid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("credited"));
        e.run();

        assertEq(e.credited(), 0, "run rolled back");
        assertEq(e.rewardPaid(), 0, "no reward recorded");
        assertEq(e.unpaid(), 0, "no shortfall recorded");
        assertEq(e.xpToken().balanceOf(address(e)), 0, "holder received nothing");
        assertEq(e.xpToken().balanceOf(address(e.xp())), 0, "pool holds nothing");
        (,,, uint256 total,) = e.xp().noteData(0);
        assertEq(total, 0, "note was not left short");
        assertFalse(e.xp().initialized(), "initialize rolled back");
    }

    /// An existing note is checkpointed at the fair total, and the position reward
    /// pays that amount.
    function test_patched_initializeCreditsElapsedBonus() public {
        MockXP token = new MockXP();
        MockKerosene kerosene = new MockKerosene();
        MockDyad dyad = new MockDyad();
        DyadXPv2 xp = new DyadXPv2(address(token), address(kerosene), address(dyad));
        xp.seedExisting(0);

        NoteXPData memory beforeInit = _note(xp);
        uint256 fair = xp._computeXP(beforeInit);
        assertEq(fair, 1e18 + 1e25, "one second of bonus");
        assertEq(block.timestamp, 1, "replay timestamp");

        token.mint(address(xp), fair);
        xp.initialize();

        NoteXPData memory stored = _note(xp);
        assertEq(stored.totalXP, fair, "initialize stores _computeXP");
        assertEq(stored.lastXP, 1e18, "lastXP unchanged");
        assertEq(stored.lastAction, uint40(block.timestamp), "elapsed window closed");
        assertEq(stored.keroseneDeposited, uint96(1e18), "deposit refreshed");
        assertEq(xp._computeXP(stored), 1e18, "a later accrual adds nothing this second");

        xp.claimPositionReward(0, address(this));
        assertEq(token.balanceOf(address(this)), fair, "position reward pays the fair XP");
        assertEq(token.balanceOf(address(xp)), 0, "pool empty");

        vm.expectRevert(bytes("init"));
        xp.initialize();
    }

    function _note(DyadXPv2 xp) internal view returns (NoteXPData memory data) {
        (data.lastAction, data.keroseneDeposited, data.lastXP, data.totalXP, data.dyadMinted) = xp.noteData(0);
    }
}
