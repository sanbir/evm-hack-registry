// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.split rounds the
// new lock end down to WEEK, ((block.timestamp + MAXTIME) / WEEK) * WEEK, the expression
// create_lock already uses and the one Pashov's H-07 recommendation gives. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58018-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.sol";

// Patch verification for finding 58018 (KittenSwap VotingEscrow.split skips the week rounding).
// The control (the unrounded split lock outvotes the honest lock and takes the prize on the
// original code) is the PoC's own test,
// test/58018-h-07-inconsistent-rounding-of-lock-time-causes-voting-power_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58018PatchTest is Test {
    uint256 internal constant POWER_ROUNDED = 62_899_199;
    uint256 internal constant ROUNDED_END = 62_899_200; // ((1 + MAXTIME) / WEEK) * WEEK

    /// Same run, patched VotingEscrow: the split lock gets the same week-aligned end and the
    /// same 62899199 power as the honest lock, so the exploit's check that it got the larger
    /// 63072000 power fails and the whole run (votes, prize) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Governor gov = e.gov();
        Token reward = e.reward();

        vm.expectRevert(bytes("unrounded power"));
        e.run();

        assertEq(reward.balanceOf(address(this)), 0, "attacker got no REWARD");
        assertEq(reward.balanceOf(address(gov)), 1_000 ether, "governor keeps the prize");
        assertFalse(gov.finalized(), "vote not finalized");
        assertEq(gov.yesVotes(), 0, "no yes votes");
        assertEq(gov.noVotes(), 0, "no no votes");
    }

    /// The same attack steps without the exploit's own checks: on the patched code the split
    /// lock is worth exactly the honest lock, the yes vote only ties, and finalize reverts.
    function test_patched_splitCannotOutvoteSameDeposit() public {
        Token lockToken = new Token("Lock", "LOCK");
        Token reward = new Token("Reward", "REWARD");
        VotingEscrow ve = new VotingEscrow(lockToken);
        Governor gov = new Governor(ve, reward);
        HonestVoter honest = new HonestVoter();
        uint256 amount = ve.MAXTIME();
        lockToken.mint(address(honest), amount);
        lockToken.mint(address(this), amount);
        reward.mint(address(gov), gov.PRIZE());

        uint256 honestId = honest.lockAndVote(lockToken, ve, gov);
        lockToken.approve(address(ve), amount);
        uint256 mine = ve.create_lock(amount);
        (, uint256 splitId) = ve.split(mine, amount);

        (, uint256 honestEnd) = ve.locked(honestId);
        (, uint256 splitEnd) = ve.locked(splitId);
        assertEq(honestEnd, ROUNDED_END, "create_lock end");
        assertEq(splitEnd, ROUNDED_END, "split end is week-aligned");
        assertEq(ve.votingPower(honestId), POWER_ROUNDED, "honest power");
        assertEq(ve.votingPower(splitId), POWER_ROUNDED, "split power equals honest power");

        // The week-step checkpoint now visits the split lock's end.
        (int128 seen, bool hitSplitEnd) = ve.slopeSeenByCheckpoint(splitEnd, splitEnd);
        assertTrue(hitSplitEnd, "checkpoint reaches the split end");
        assertEq(seen, -3, "honest, attacker and split slopes all at the week end");

        gov.vote(splitId, true);
        assertEq(gov.yesVotes(), POWER_ROUNDED, "yes");
        assertEq(gov.noVotes(), POWER_ROUNDED, "no");
        vm.expectRevert(bytes("not passed"));
        gov.finalize(address(this));
        assertEq(reward.balanceOf(address(this)), 0, "no prize");
        console2.log("patched split power", ve.votingPower(splitId));
    }

    /// split still works for honest users: a partial split conserves the amount, both new
    /// NFTs get the week-aligned max-lock end, and the original NFT is cleared. Later in the
    /// week the end still rounds down to the last Thursday boundary within MAXTIME.
    function test_patched_partialSplitKeepsAmountsAndAlignsEnd() public {
        Token lockToken = new Token("Lock", "LOCK");
        VotingEscrow ve = new VotingEscrow(lockToken);
        uint256 amount = ve.MAXTIME();
        lockToken.mint(address(this), amount * 2);
        lockToken.approve(address(ve), type(uint256).max);

        uint256 a = ve.create_lock(amount);
        (uint256 id1, uint256 id2) = ve.split(a, amount / 4);
        (int128 amt1, uint256 end1) = ve.locked(id1);
        (int128 amt2, uint256 end2) = ve.locked(id2);
        (int128 amtOld, uint256 endOld) = ve.locked(a);
        assertEq(uint256(uint128(amt1)), amount - amount / 4, "remainder NFT");
        assertEq(uint256(uint128(amt2)), amount / 4, "split NFT");
        assertEq(amtOld, 0, "old NFT cleared");
        assertEq(endOld, 0, "old end cleared");
        assertEq(ve.ownerOf(id1), address(this), "owner 1");
        assertEq(ve.ownerOf(id2), address(this), "owner 2");
        assertEq(end1, ROUNDED_END, "end 1 aligned");
        assertEq(end2, ROUNDED_END, "end 2 aligned");
        assertEq(ve.votingPower(id1) + ve.votingPower(id2) + 1, POWER_ROUNDED, "powers add up (rounding)");

        vm.warp(1 + 3 days + 5 hours);
        uint256 b = ve.create_lock(amount);
        (, uint256 id4) = ve.split(b, amount);
        (, uint256 end4) = ve.locked(id4);
        (, uint256 endB) = ve.locked(b + 1);
        uint256 expected = ((block.timestamp + ve.MAXTIME()) / ve.WEEK()) * ve.WEEK();
        assertEq(end4, expected, "split end rounds down at a later timestamp");
        assertEq(endB, expected, "remainder end too");
        assertEq(end4 % ve.WEEK(), 0, "Thursday boundary");
        assertLe(end4, block.timestamp + ve.MAXTIME(), "never past MAXTIME");
    }
}
