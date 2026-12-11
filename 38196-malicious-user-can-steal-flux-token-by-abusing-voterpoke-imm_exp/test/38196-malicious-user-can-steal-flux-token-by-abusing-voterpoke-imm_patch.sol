// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FluxToken.accrueFlux credits a
// token's claimableFlux at most once per 2-week epoch, tracked in a new fluxAccrued mapping
// appended after unclaimedFlux. Everything else is byte-for-byte the vulnerable file,
// including the Exploit, the Voter / VotingEscrow doubles and the attack it runs.
import {
    Exploit,
    FluxToken,
    VotingEscrowDouble,
    VoterDouble
} from "../patch/src/test/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm.sol";

// Patch verification for finding 38196 (FLUX over-mint by repeated Voter.poke in one epoch).
// The control (the over-mint happens on the original code) is the PoC's own test,
// test/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm_exp.sol.
//
// Run offline: forge test --offline -vv
contract FluxTokenPokePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant HOLDER = 0x2222222222222222222222222222222222222222;
    uint256 internal constant TOKEN_ID = 1;
    uint256 internal constant VOTING_POWER = 2 ether; // -> claimableFlux = 1 ether per epoch

    /// Same attack, patched FluxToken: the 2nd and 3rd poke in the epoch credit nothing, so
    /// only the fair 1 FLUX is claimable and the exploit's over-mint check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluxToken flux = FluxToken(e.fluxAddr());
        VotingEscrowDouble ve = VotingEscrowDouble(e.veAddr());
        VoterDouble voter = VoterDouble(e.voterAddr());
        assertEq(ve.claimableFlux(TOKEN_ID), 1 ether, "fair single-epoch entitlement");

        vm.expectRevert(bytes("no over-mint occurred"));
        e.run();

        // The run was rolled back: no FLUX minted, nothing left unclaimed.
        assertEq(flux.balanceOf(ATTACKER), 0, "attacker got no FLUX");
        assertEq(flux.totalSupply(), 0, "no FLUX minted");
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 0, "no unclaimed FLUX");

        // The same three pokes outside the exploit's revert: unclaimedFlux stays at one epoch's worth.
        voter.poke(TOKEN_ID);
        voter.poke(TOKEN_ID);
        voter.poke(TOKEN_ID);
        uint256 unclaimed = flux.getUnclaimedFlux(TOKEN_ID);
        assertEq(unclaimed, 1 ether, "3 pokes in one epoch accrue 1x, not 3x");

        // Claiming everything mints only the fair 1 FLUX to the holder.
        vm.prank(ATTACKER);
        flux.claimFlux(TOKEN_ID, unclaimed);
        assertEq(flux.balanceOf(ATTACKER), 1 ether, "holder minted exactly the fair 1 FLUX");
        assertEq(flux.totalSupply(), 1 ether, "total FLUX = one epoch's entitlement");
        console2.log("patched: FLUX minted after 3 pokes in one epoch", flux.balanceOf(ATTACKER));
    }

    /// Honest use still works: the first accrual of each epoch credits claimableFlux, a later
    /// epoch credits again, and claimFlux / updateFlux spend the accrued balance as before.
    function test_patched_accruesOncePerEpochAndClaims() public {
        FluxToken flux = new FluxToken(address(this)); // this = minter/voter/veALCX/admin
        VotingEscrowDouble ve = new VotingEscrowDouble(HOLDER, address(this), VOTING_POWER, TOKEN_ID);
        VoterDouble voter = new VoterDouble(address(flux));
        flux.setVeALCX(address(ve));
        flux.setVoter(address(voter));

        vm.warp(100 weeks + 3 days); // some time inside an epoch

        // Epoch N: the vote/poke accrues 1 FLUX; a later poke in the same epoch adds nothing.
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 1 ether, "epoch N credited");
        vm.warp(block.timestamp + 1 days);
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 1 ether, "same epoch: no second credit");

        // Epoch N+1: accrual resumes.
        vm.warp(block.timestamp + 2 weeks);
        voter.poke(TOKEN_ID);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 2 ether, "epoch N+1 credited");

        // The Voter can still spend flux on a boost (updateFlux).
        vm.prank(address(voter));
        flux.updateFlux(TOKEN_ID, 0.5 ether);
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 1.5 ether, "boost spent");

        // The owner claims the rest.
        vm.prank(HOLDER);
        flux.claimFlux(TOKEN_ID, 1.5 ether);
        assertEq(flux.balanceOf(HOLDER), 1.5 ether, "holder minted the accrued FLUX");
        assertEq(flux.getUnclaimedFlux(TOKEN_ID), 0, "nothing left");
    }
}
