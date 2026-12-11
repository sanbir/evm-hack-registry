// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FanToArtistStaking.redeem()
// calls _calcSinceLastPosition unconditionally, so a redeemed stake is subtracted from
// artistStake whether or not the artist is still verified. This is the change Music
// Protocol shipped in record-token commit 992783e. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin.sol";

// Patch verification for finding 59402 (redeem skips the stake discount for removed artists).
// The control (the removed artist is minted 1,000 RECORD on the original code) is the PoC's
// own test, test/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding59402PatchTest is Test {
    address internal constant STAKER = 0x1111111111111111111111111111111111111111;
    address internal constant REMOVED = 0x2222222222222222222222222222222222222222;
    address internal constant ACTIVE = 0x3333333333333333333333333333333333333333;
    uint256 internal constant STAKE = 1_000 ether;

    /// Same run, patched staking: redeeming from the removed artist now lowers its
    /// artistStake to 0, so the exploit's check that the stake was NOT discounted fails
    /// and nothing is minted to the removed artist.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("not discounted"));
        e.run();

        // The whole run was rolled back: no RECORD minted to the removed artist.
        assertEq(e.removedMinted(), 0, "removed artist minted nothing");
        assertEq(address(e.record()), address(0), "run rolled back");

        // Replaying the same steps by hand on the patched contract: the stake is
        // discounted after removal and the removed artist's share of the pot is 0.
        RECORD record = new RECORD();
        FanToArtistStaking s = new FanToArtistStaking(record, REMOVED, ACTIVE);
        s.stakeFor(REMOVED, STAKER, STAKE);
        s.stakeFor(ACTIVE, STAKER, STAKE);
        s.removeArtist(REMOVED);
        s.redeem(REMOVED, STAKER);
        assertEq(s.artistStake(REMOVED), 0, "removed artist's stake discounted");
        assertEq(s.skippedRedeem(), 0, "nothing skipped");
        s.getReward(REMOVED);
        s.getReward(ACTIVE);
        assertEq(record.balanceOf(REMOVED), 0, "removed artist minted 0 RECORD");
        assertEq(record.balanceOf(ACTIVE), 2_000 ether, "active artist takes the full pot");
        console2.log("patched: removed artist RECORD", record.balanceOf(REMOVED));
        console2.log("patched: active artist RECORD", record.balanceOf(ACTIVE));
    }

    /// Honest flows still work: redeeming from a verified artist discounts its stake as
    /// before, partial redeems by one staker leave other stakers' stake in place, and the
    /// pot is split by the remaining stake.
    function test_patched_redeemAndRewardsStillWork() public {
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        RECORD record = new RECORD();
        FanToArtistStaking s = new FanToArtistStaking(record, REMOVED, ACTIVE);

        s.stakeFor(ACTIVE, alice, 600 ether);
        s.stakeFor(ACTIVE, bob, 400 ether);
        s.stakeFor(REMOVED, alice, 1_000 ether);
        assertEq(s.artistStake(ACTIVE), 1_000 ether, "active stake");

        // Verified artist: unchanged behaviour, bob's 400 is removed, alice's 600 stays.
        s.redeem(ACTIVE, bob);
        assertEq(s.artistStake(ACTIVE), 600 ether, "verified artist discounted");
        (uint256 bobLeft) = s._stake(ACTIVE, bob);
        assertEq(bobLeft, 0, "bob's stake cleared");
        (uint256 aliceLeft) = s._stake(ACTIVE, alice);
        assertEq(aliceLeft, 600 ether, "alice's stake untouched");

        // A second redeem of an emptied position is a no-op.
        s.redeem(ACTIVE, bob);
        assertEq(s.artistStake(ACTIVE), 600 ether, "no double discount");

        // Before any redeem on the other artist the pot is split 1000:600.
        s.getReward(ACTIVE);
        assertEq(record.balanceOf(ACTIVE), 2_000 ether * 600 / 1_600, "active share 600/1600");

        // Removing the other artist does not change its stake; redeeming then does.
        s.removeArtist(REMOVED);
        assertEq(s.artistStake(REMOVED), 1_000 ether, "removal alone keeps stake");
        s.redeem(REMOVED, alice);
        assertEq(s.artistStake(REMOVED), 0, "removed artist discounted on redeem");

        vm.expectRevert(bytes("verified"));
        s.stakeFor(REMOVED, alice, 1 ether);
    }
}
