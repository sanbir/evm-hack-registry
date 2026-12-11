// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter.poke() carries the
// real Voter's onlyNewEpoch guard and _vote() records lastVoted, so a token can be
// poked (and accrue FLUX) at most once per 2-week epoch. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38110-infinite-minting-of-flux-through-voterpoke-immunefi-alchemix.sol";

// Patch verification for finding 38110 (infinite FLUX minting through Voter.poke()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38110-infinite-minting-of-flux-through-voterpoke-immunefi-alchemix_exp.sol.
//
// Run offline: forge test --offline -vv
contract InfinitePokeMintingPatchTest is Test {
    // Same block timestamp the EVM Playground replays the attack at (2024-01-24).
    uint256 constant START = 1706075008;
    uint256 constant EPOCH = 2 weeks;

    function setUp() public {
        vm.warp(START);
    }

    /// Same attack, patched Voter: the first poke+claim goes through (one legitimate
    /// accrual), the second poke in the same epoch reverts and rolls back the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluxToken flux = e.flux();

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        e.run();

        // Nothing was minted and nothing is left accrued: the revert undid the run.
        assertEq(flux.balanceOf(address(e)), 0, "no FLUX minted");
        assertEq(flux.getUnclaimedFlux(e.TOKEN_ID()), 0, "no FLUX accrued");
        assertEq(e.voter().lastVoted(e.TOKEN_ID()), 0, "no vote recorded");
        console.log("FLUX minted to the attacker after the patched run:", flux.balanceOf(address(e)));
    }

    /// Honest use still works: one poke per epoch accrues and claims the position's
    /// FLUX, a second poke in the same epoch is refused, and the next epoch accrues again.
    function test_patched_onePokePerEpochStillAccrues() public {
        VotingEscrow ve = new VotingEscrow();
        FluxToken flux = new FluxToken();
        Voter voter = new Voter(flux);
        flux.setVoter(address(voter));
        flux.setVotingEscrow(address(ve));
        flux.setOwner(1, address(this));
        ve.setClaimable(1, 1 ether);

        // Epoch 1: the first poke accrues and can be claimed.
        voter.poke(1);
        assertEq(voter.lastVoted(1), START, "vote time recorded");
        flux.claimFlux(1, flux.getUnclaimedFlux(1));
        assertEq(flux.balanceOf(address(this)), 1 ether, "epoch 1: one accrual");

        // Same epoch: a repeat poke is refused.
        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        voter.poke(1);

        // Next epoch: poking accrues again.
        vm.warp(START + EPOCH);
        voter.poke(1);
        flux.claimFlux(1, flux.getUnclaimedFlux(1));
        assertEq(flux.balanceOf(address(this)), 2 ether, "epoch 2: one more accrual");
        console.log("FLUX after two epochs (one poke each):", flux.balanceOf(address(this)));
    }

    /// The bound holds for any number of extra pokes: N attempts in one epoch still
    /// mint exactly one epoch's FLUX.
    function test_patched_repeatedPokesBoundedToOneAccrual() public {
        VotingEscrow ve = new VotingEscrow();
        FluxToken flux = new FluxToken();
        Voter voter = new Voter(flux);
        flux.setVoter(address(voter));
        flux.setVotingEscrow(address(ve));
        flux.setOwner(1, address(this));
        ve.setClaimable(1, 1 ether);

        voter.poke(1);
        for (uint256 i = 0; i < 7; i++) {
            vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
            voter.poke(1);
        }
        flux.claimFlux(1, flux.getUnclaimedFlux(1));
        assertEq(flux.balanceOf(address(this)), 1 ether, "8 poke attempts, 1 accrual");
    }
}
