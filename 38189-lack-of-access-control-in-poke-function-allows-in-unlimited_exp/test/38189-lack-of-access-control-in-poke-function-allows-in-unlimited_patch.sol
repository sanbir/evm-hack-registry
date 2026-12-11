// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter.poke() carries the
// same onlyNewEpoch(_tokenId) modifier as vote()/reset(), so FLUX can be accrued through
// poke() at most once per epoch. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/38189-lack-of-access-control-in-poke-function-allows-in-unlimited.sol";

// Patch verification for finding 38189 (Voter.poke() missing the onlyNewEpoch guard).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38189-lack-of-access-control-in-poke-function-allows-in-unlimited_exp.sol.
//
// Run offline: forge test --offline -vv
contract PokeEpochGuardPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant TOKEN_ID = 1;
    uint256 internal constant DURATION = 2 weeks;

    /// Same attack, same state as the Playground replay (block.timestamp = 1, epoch 0):
    /// the guarded poke() reverts, so run() is rolled back and nothing is over-minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        e.run();

        // The whole run is rolled back: no FLUX credited, no excess, no marker minted.
        assertEq(e.buggyUnclaimed(), 0, "no FLUX credited");
        assertEq(e.excessOverMint(), 0, "no over-mint");
        assertEq(e.attackerMarkerBalance(), 0, "attacker credited nothing");
        assertEq(e.pokeCount(), 0, "attack did not complete");
        assertEq(e.markerAddr(), address(0), "marker never deployed");
    }

    /// The same attack in the middle of a real epoch: the first poke accrues the one
    /// legitimate epoch entitlement, the second poke in the same epoch reverts on the
    /// restored guard, and run() is rolled back.
    function test_patched_exploitBlockedMidEpoch() public {
        vm.warp(10 * DURATION + 3 days);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        e.run();

        assertEq(e.excessOverMint(), 0, "no over-mint");
        assertEq(e.attackerMarkerBalance(), 0, "attacker credited nothing");
    }

    /// Repeated pokes by the token owner inside one epoch: only the first accrues; the
    /// repeat reverts and unclaimed FLUX stays at exactly one epoch's entitlement.
    function test_patched_repeatPokeInEpochReverts() public {
        vm.warp(10 * DURATION + 3 days);
        (, FluxToken flux, Voter voter) = _deploy();

        vm.prank(ATTACKER);
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 1 ether, "first poke accrues 1x");

        vm.warp(block.timestamp + 1 days); // still the same epoch
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        voter.poke(TOKEN_ID);

        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 1 ether, "capped at one epoch");
    }

    /// Honest use still works: the owner (or the admin) can poke once in every new epoch
    /// and accrues one epoch of FLUX each time; vote() is unchanged; strangers are refused.
    function test_patched_pokeAccruesOncePerEpoch() public {
        vm.warp(10 * DURATION + 3 days);
        (, FluxToken flux, Voter voter) = _deploy();

        // Epoch N: the owner pokes.
        vm.prank(ATTACKER);
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 1 ether, "epoch N accrual");
        assertEq(voter.lastVoted(TOKEN_ID), block.timestamp, "lastVoted stamped");
        assertEq(voter.lastTotalPower(), 2 ether, "vote power = veALCX balance");

        // Epoch N+1: the admin (deployer) pokes on the owner's behalf.
        vm.warp(block.timestamp + DURATION);
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 2 ether, "epoch N+1 accrual");

        // Epoch N+2: vote() still works and accrues once.
        vm.warp(block.timestamp + DURATION);
        vm.prank(ATTACKER);
        voter.vote(TOKEN_ID, new address[](0), new uint256[](0), 0);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 3 ether, "epoch N+2 accrual via vote");

        // Epoch N+3: someone who neither owns the token nor is admin is still refused.
        vm.warp(block.timestamp + DURATION);
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("not approved or owner"));
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 3 ether, "one accrual per epoch overall");
    }

    function _deploy() internal returns (VotingEscrow escrow, FluxToken flux, Voter voter) {
        escrow = new VotingEscrow();
        flux = new FluxToken(address(escrow));
        voter = new Voter(address(escrow), address(flux));
        flux.setVoter(address(voter));
        escrow.setToken(TOKEN_ID, ATTACKER, 2 ether); // claimableFlux == 1 ether per epoch
    }
}
