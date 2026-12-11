// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter.poke() carries the
// onlyNewEpoch(_tokenId) modifier from Alchemix's Voter.sol, and _vote() records
// lastVoted[_tokenId] as the real Voter._vote does. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu.sol";

// Patch verification for finding 38109 (Voter.poke() missing onlyNewEpoch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_exp.sol.
//
// Run offline: forge test --offline -vv
contract RepeatedPokeAccrualPatchTest is Test {
    // The Playground bundle's block timestamp (2024-01-24). Forge starts at
    // timestamp 1, which lies in epoch 0, where onlyNewEpoch blocks every token
    // (as in the real Voter), so warp to a realistic time first.
    uint256 constant TS = 1706075008;
    uint256 constant DURATION = 2 weeks;

    function setUp() public {
        vm.warp(TS);
    }

    /// Same attack, patched Voter: the first poke() accrues one epoch's FLUX, the
    /// second poke() in the same transaction reverts, and the whole run() unwinds.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        FluxToken flux = exploit.flux();
        uint256 tokenId = exploit.TOKEN_ID();

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        exploit.run();

        // No FLUX was accrued or minted: the run was rolled back.
        assertEq(flux.getUnclaimedFlux(tokenId), 0, "no unclaimed FLUX accrued");
        assertEq(flux.balanceOf(address(exploit)), 0, "no FLUX minted to the attacker");
        console.log("attacker FLUX after blocked run:", flux.balanceOf(address(exploit)));
    }

    function _deploy() internal returns (FluxToken flux, Voter voter) {
        VotingEscrow ve = new VotingEscrow();
        flux = new FluxToken();
        voter = new Voter(flux);
        flux.setVoter(address(voter));
        flux.setVotingEscrow(address(ve));
        flux.setOwner(1, address(this));
        ve.setClaimable(1, 1 ether);
    }

    /// Honest use: one poke() per epoch accrues exactly one epoch's FLUX, a repeat in the
    /// same epoch is refused, and the accrued amount can be claimed.
    function test_patched_onePokePerEpochAccruesOnce() public {
        (FluxToken flux, Voter voter) = _deploy();

        voter.poke(1);
        assertEq(flux.getUnclaimedFlux(1), 1 ether, "first poke accrues one epoch");
        assertEq(voter.lastVoted(1), TS, "lastVoted recorded");

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        voter.poke(1);
        assertEq(flux.getUnclaimedFlux(1), 1 ether, "repeat poke adds nothing");

        flux.claimFlux(1, 1 ether);
        assertEq(flux.balanceOf(address(this)), 1 ether, "legitimate accrual claimed");
    }

    /// Honest use across epochs: once the next epoch starts, poke() works again and
    /// accrues that epoch's FLUX, so the guard caps accrual without freezing it.
    function test_patched_pokeWorksAgainNextEpoch() public {
        (FluxToken flux, Voter voter) = _deploy();

        voter.poke(1);
        vm.warp((TS / DURATION + 1) * DURATION); // first second of the next epoch
        voter.poke(1);
        assertEq(flux.getUnclaimedFlux(1), 2 ether, "one accrual per epoch over two epochs");

        flux.claimFlux(1, 2 ether);
        assertEq(flux.balanceOf(address(this)), 2 ether, "both epochs claimed");
        console.log("FLUX claimed over two epochs:", flux.balanceOf(address(this)));
    }
}
