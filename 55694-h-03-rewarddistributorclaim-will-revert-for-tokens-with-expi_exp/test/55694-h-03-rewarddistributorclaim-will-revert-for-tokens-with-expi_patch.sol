// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsDistributor.claim
// pays an expired lock's owner in PEG instead of calling deposit_for. Everything
// else is the vulnerable file, including Exploit.run and RewardsDistributorFixed.
import "../patch/src/test/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi.sol";

// Patch verification for finding 55694 (RewardsDistributor.claim reverts on an expired lock).
// The control (the expired claim reverts and 1000 PEG stays in the distributor) is the
// PoC's own test, test/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55694PatchTest is Test {
    uint256 constant REWARD = 1_000 ether;
    uint256 constant LOCK = 1 ether;

    /// Same attack, patched distributor: the expired claim succeeds and pays the
    /// lock owner, so Exploit.run's require(!expiredClaimed) reverts and the run
    /// is rolled back. Replaying the same claims leaves nothing stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("expired claim must revert"));
        e.run();

        assertEq(address(e.token()), address(0), "run rolled back");
        assertEq(address(e.dist()), address(0), "distributor not left behind");
        assertFalse(e.expiredClaimed(), "expired claim flag unset");
        assertEq(e.stuckInDistributor(), 0, "no stuck PEG recorded");

        PegToken token = new PegToken();
        VotingEscrow escrow = new VotingEscrow(token);
        RewardsDistributor dist = new RewardsDistributor(token, address(escrow));

        token.mint(address(this), LOCK * 2 + REWARD * 2);
        token.approve(address(escrow), LOCK * 2);
        token.approve(address(dist), REWARD * 2);
        escrow.create_lock(1, LOCK, block.timestamp);
        escrow.create_lock(2, LOCK, block.timestamp + 4 weeks);
        dist.notifyReward(1, REWARD);
        dist.notifyReward(2, REWARD);

        uint256 paid = dist.claim(1);
        assertEq(paid, REWARD, "expired claim paid");
        assertEq(token.balanceOf(address(this)), REWARD, "owner received expired reward");
        assertEq(token.balanceOf(address(dist)), REWARD, "live reward still in distributor");

        dist.claim(2);
        (int128 amt,) = escrow.locked(2);
        assertEq(uint256(int256(amt)), LOCK + REWARD, "live lock compounded");
        assertEq(token.balanceOf(address(dist)), 0, "nothing stuck");
        assertEq(dist.token_last_balance(), 0, "tracked balance cleared");
    }

    /// Honest claims still work: a live lock compounds into the escrow, and an
    /// expired lock (end == now) pays its owner in PEG.
    function test_patched_expiredAndLiveClaimsStillWork() public {
        PegToken token = new PegToken();
        VotingEscrow escrow = new VotingEscrow(token);
        RewardsDistributor dist = new RewardsDistributor(token, address(escrow));
        address owner = address(0xB0B);

        token.mint(owner, LOCK * 2 + REWARD * 2);
        vm.startPrank(owner);
        token.approve(address(escrow), LOCK * 2);
        token.approve(address(dist), REWARD * 2);
        escrow.create_lock(1, LOCK, block.timestamp);
        escrow.create_lock(2, LOCK, block.timestamp + 4 weeks);
        dist.notifyReward(1, REWARD);
        dist.notifyReward(2, REWARD);

        uint256 expiredPaid = dist.claim(1);
        uint256 livePaid = dist.claim(2);
        vm.stopPrank();

        assertEq(expiredPaid, REWARD, "expired amount");
        assertEq(livePaid, REWARD, "live amount");
        assertEq(token.balanceOf(owner), REWARD, "owner received expired PEG");
        (int128 expiredAmt,) = escrow.locked(1);
        (int128 liveAmt,) = escrow.locked(2);
        assertEq(uint256(int256(expiredAmt)), LOCK, "expired lock not increased");
        assertEq(uint256(int256(liveAmt)), LOCK + REWARD, "live lock compounded");
        assertEq(token.balanceOf(address(dist)), 0, "distributor empty");
        assertEq(escrow.ownerOf(1), owner, "expired owner recorded");
        assertEq(escrow.ownerOf(2), owner, "live owner recorded");
    }
}
