// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.split rounds the
// new unlock time down to the week, ((block.timestamp + MAXTIME) / WEEK) * WEEK, exactly as
// create_lock does. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.sol";

// Patch verification for finding 58158 (KittenSwap VotingEscrow.split does not round the
// lock end to the week). The control (the inflation happens on the original code) is the
// PoC's own test, test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58158PatchTest is Test {
    uint256 internal constant FAIR_POWER = 62_899_199 ether; // week-aligned max lock at t = 1
    uint256 internal constant WEEK_END = 62_899_200; // ((1 + MAXTIME) / WEEK) * WEEK

    /// Same run, patched VotingEscrow: the split child ends on the week boundary and is worth
    /// exactly the honest lock, so the exploit's check that it got the unrounded end fails and
    /// the whole run (locks, split, claim) is rolled back. No REWARD is paid.
    function test_patched_exploitBlocked() public {
        assertEq(block.timestamp, 1, "timestamp");
        Exploit e = new Exploit();
        Token reward = e.reward();
        Governor gov = e.gov();

        vm.expectRevert(bytes("raw end"));
        e.run();

        assertEq(reward.balanceOf(address(this)), 0, "nothing claimed");
        assertEq(reward.balanceOf(address(gov)), LOCK_AMOUNT, "governor keeps its REWARD");
        assertEq(gov.paid(), 0, "governor paid nothing");
        assertEq(e.inflatedPower(), 0, "run rolled back");

        // The same steps, driven directly against a fresh patched escrow: the split child is
        // worth the week-aligned power, not 63072000 ether, and no slope is left behind.
        Token lock = new Token("Kitten Lock", "LOCK");
        Token rew = new Token("Reward", "REWARD");
        VotingEscrow ve = new VotingEscrow(lock);
        Governor g = new Governor(ve, rew);
        lock.mint(address(this), LOCK_AMOUNT * 2);
        rew.mint(address(g), LOCK_AMOUNT);
        lock.approve(address(ve), type(uint256).max);

        uint256 honestId = ve.create_lock(LOCK_AMOUNT);
        uint256 parent = ve.create_lock(LOCK_AMOUNT);
        (, uint256 splitId) = ve.split(parent, LOCK_AMOUNT);
        assertEq(ve.rawEnd(), WEEK_END, "split end on the week grid");
        assertEq(ve.votingPower(splitId), ve.votingPower(honestId), "split power == honest power");
        assertEq(ve.votingPower(splitId), FAIR_POWER, "62899199 ether, not 63072000");
        assertEq(ve.slopeAt(105 weeks), 0, "both expiries applied, no residual slope");

        g.claim(splitId, address(this));
        assertEq(rew.balanceOf(address(this)), FAIR_POWER, "claim pays the fair power only");
        console2.log("patched split power (ether)", ve.votingPower(splitId) / 1 ether);
    }

    /// An honest partial split still works: both children end on the same week boundary as a
    /// fresh max lock, their power adds up to the parent's, and the global slope drops to zero
    /// once that week has passed.
    function test_patched_partialSplitStaysOnWeekGrid() public {
        Token lock = new Token("Kitten Lock", "LOCK");
        VotingEscrow ve = new VotingEscrow(lock);
        lock.mint(address(this), LOCK_AMOUNT);
        lock.approve(address(ve), type(uint256).max);

        uint256 id = ve.create_lock(LOCK_AMOUNT);
        uint256 parentPower = ve.votingPower(id);
        assertEq(parentPower, FAIR_POWER, "parent power");

        (uint256 id1, uint256 id2) = ve.split(id, LOCK_AMOUNT / 2);
        (int128 a1, uint256 end1) = ve.locked(id1);
        (int128 a2, uint256 end2) = ve.locked(id2);
        assertEq(uint256(uint128(a1)) + uint256(uint128(a2)), LOCK_AMOUNT, "amount conserved");
        assertEq(end1, WEEK_END, "child 1 ends on the week");
        assertEq(end2, WEEK_END, "child 2 ends on the week");
        assertEq(ve.ownerOf(id), address(0), "parent burned");
        assertEq(ve.ownerOf(id1), address(this), "child 1 owned");
        assertEq(ve.ownerOf(id2), address(this), "child 2 owned");
        assertEq(ve.votingPower(id1) + ve.votingPower(id2), parentPower, "power conserved");

        assertEq(ve.globalSlope(), int128(uint128(1 ether)), "slope booked");
        assertEq(ve.scheduledChange(WEEK_END), -int128(uint128(1 ether)), "expiry on the week slot");
        assertEq(ve.slopeAt(WEEK_END - 1), int128(uint128(1 ether)), "still live before the end");
        assertEq(ve.slopeAt(105 weeks), 0, "removed at the week boundary");
    }
}
