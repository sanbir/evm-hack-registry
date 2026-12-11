// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow._checkpoint builds
// initial_last_point as a fresh Point from last_point's four fields, as Pashov's H-05
// recommendation asks, instead of aliasing last_point. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor.sol";

// Patch verification for finding 58016 (KittenSwap VotingEscrow, last_point.blk frozen by a
// shared memory struct). The control (the block stays 800000 and the claim pays the decayed
// 604.8 ether on the original code) is the PoC's own test,
// test/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor_exp.sol.
//
// Run offline: forge test --offline -vv
contract SharedPointPatchTest is Test {
    uint256 internal constant BLOCK = 1_000_000;
    uint256 internal constant WHEN = 1_700_697_600;
    uint256 internal constant LOW = 604_800_000_000_000_000_000;
    uint256 internal constant HIGH = 1_209_600_000_000_000_000_000;

    function setUp() public {
        vm.roll(BLOCK);
        vm.warp(WHEN);
    }

    /// Same run, patched escrow: the week point now records block 899999, so the read at
    /// block 850000 returns the full 1209.6 ether bias. The escrow was funded with only the
    /// 604.8 ether the buggy read pays, so the transfer reverts with "bal" and the run is
    /// rolled back. The voter is never paid the decayed bias.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VotingEscrow escrow = e.escrow();
        MockToken token = e.token();

        vm.expectRevert(bytes("bal"));
        e.run();

        // Nothing happened: no decayed payout, no frozen block recorded.
        assertEq(token.balanceOf(address(e)), 0, "voter not paid the decayed bias");
        assertEq(token.balanceOf(address(escrow)), 0, "funding rolled back");
        assertEq(escrow.historicalBlk(), 0, "no checkpoint stored");
        assertEq(escrow.paidBias(), 0, "no claim recorded");

        // The same escrow, funded with the full bias, now pays it and records the advanced block.
        token.mint(address(escrow), HIGH);
        uint256 paid = escrow.checkpointAndClaim(address(this));
        assertEq(escrow.historicalBlk(), 899_999, "one week of block slope");
        assertEq(paid, HIGH, "read at block 850000 keeps the full bias");
        assertEq(token.balanceOf(address(this)), HIGH, "voter paid 1209.6 ether");
        emit log_named_uint("patched historicalBlk", escrow.historicalBlk());
        emit log_named_uint("patched paid", paid);
    }

    /// The patched checkpoint extrapolates the week point's block from the original point,
    /// matches the PoC's reference VotingEscrowFixed, and the lookup still returns the later
    /// (decayed) point when the query block really is past it.
    function test_patched_checkpointExtrapolatesBlock() public {
        MockToken token = new MockToken();
        VotingEscrow escrow = new VotingEscrow(address(token));
        token.mint(address(escrow), 2 * HIGH);

        uint256 paid = escrow.checkpointAndClaim(address(this));
        (int128 bias0, int128 slope0, uint256 ts0, uint256 blk0) = escrow.pointHistory(0);
        (int128 bias1, int128 slope1, uint256 ts1, uint256 blk1) = escrow.pointHistory(1);
        assertEq(blk0, 800_000, "old point block");
        assertEq(uint256(int256(bias0)), HIGH, "old point bias");
        assertEq(blk1, 899_999, "week point block advanced");
        assertEq(uint256(int256(bias1)), LOW, "week point bias decayed by one week");
        assertEq(slope0, slope1, "slope unchanged");
        assertEq(ts1, ts0 + 7 days, "week point is one week later");
        assertEq(paid, HIGH, "block 850000 is before the week point: full bias");

        VotingEscrowFixed fixedRef = new VotingEscrowFixed();
        (uint256 refBlk, uint256 refVotes) = fixedRef.checkpoint();
        assertEq(blk1, refBlk, "same block as the PoC's fixed reference");
        assertEq(paid, refVotes, "same votes as the PoC's fixed reference");

        // Half the blocks over the same two weeks: the week point is block 849999, which is
        // <= 850000, so the lookup correctly returns the decayed point.
        vm.roll(900_000);
        MockToken token2 = new MockToken();
        VotingEscrow escrow2 = new VotingEscrow(address(token2));
        token2.mint(address(escrow2), HIGH);
        uint256 paid2 = escrow2.checkpointAndClaim(address(this));
        assertEq(escrow2.historicalBlk(), 849_999, "half the block slope");
        assertEq(paid2, LOW, "query block past the week point: decayed bias");
    }
}
