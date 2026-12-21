// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): carryVoteForward()
// now requires veKitten.isApprovedOrOwner, as Pashov H-03 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import {
    Exploit,
    Voter,
    VeKitten,
    MarkerToken,
    SINK
} from "../patch/src/test/61953-h-03-permissionless-voting-through-votercarryvoteforward-pas.sol";

// Patch verification for finding 61953 (permissionless carryVoteForward).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61953-h-03-permissionless-voting-through-votercarryvoteforward-pas_exp.sol.
//
// Run offline: forge test --offline -vv
contract KittenSwapCarryVoteForwardPatchTest is Test {
    /// Same attack, patched Voter: the unauthorized carryVoteForward reverts, so
    /// the victim's period-1 vote is not recast and the sink is not credited.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        VeKitten veKitten = e.veKitten();
        MarkerToken marker = e.marker();

        uint256 tokenId = e.TOKEN_ID();
        uint256 weight = e.VOTE_WEIGHT();
        address pool = e.POOL();
        uint256 fromPeriod = e.FROM_PERIOD();
        uint256 nextPeriod = fromPeriod + 1;

        assertFalse(veKitten.isApprovedOrOwner(address(e), tokenId), "attacker must be unauthorized");
        assertEq(voter.poolWeight(fromPeriod, pool), weight, "honest period-1 vote missing");
        assertEq(voter.poolWeight(nextPeriod, pool), 0, "period 2 already voted");

        vm.expectRevert(Voter.NotApprovedOrOwner.selector);
        e.run();

        // Harm does not happen: period-2 weight stays 0 and the sink is empty.
        assertEq(voter.poolWeight(nextPeriod, pool), 0, "unauthorized vote carried forward");
        assertEq(e.carriedWeight(), 0, "carried weight stored");
        assertEq(marker.balanceOf(SINK), 0, "harm recorded at sink");
        assertEq(voter.poolWeight(fromPeriod, pool), weight, "honest period-1 vote disturbed");
    }

    /// The owner and an approved spender can still carry a vote forward, vote()
    /// still works, and an unrelated caller is rejected.
    function test_patched_ownerAndApprovedCanCarryVoteForward() public {
        VeKitten veKitten = new VeKitten();
        Voter voter = new Voter(veKitten);
        address pool = address(0xB00B);
        address gauge = address(0x6A06);
        voter.setGauge(pool, gauge);

        uint256 ownerToken = 42;
        uint256 approvedToken = 43;
        uint256 weight = 1000e18;
        address operator = address(0xA11CE);
        address stranger = address(0xBAD);

        veKitten.mint(address(this), ownerToken);
        veKitten.mint(address(this), approvedToken);

        address[] memory pools = new address[](1);
        pools[0] = pool;
        uint256[] memory weights = new uint256[](1);
        weights[0] = weight;

        voter.vote(ownerToken, pools, weights);
        voter.vote(approvedToken, pools, weights);
        assertEq(voter.poolWeight(1, pool), weight * 2, "honest votes land in period 1");

        voter.advancePeriod();
        assertEq(voter.getCurrentPeriod(), 1, "clock");

        vm.prank(stranger);
        vm.expectRevert(Voter.NotApprovedOrOwner.selector);
        voter.carryVoteForward(ownerToken, 1);
        assertEq(voter.poolWeight(2, pool), 0, "stranger must not carry");

        voter.carryVoteForward(ownerToken, 1);
        assertEq(voter.poolWeight(2, pool), weight, "owner carry recasts 1000e18");

        veKitten.approve(operator, approvedToken);
        vm.prank(operator);
        voter.carryVoteForward(approvedToken, 1);
        assertEq(voter.poolWeight(2, pool), weight * 2, "approved carry recasts the second 1000e18");
    }
}
