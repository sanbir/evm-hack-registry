// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.merge() also
// requires that `_from` has not voted/reset in the current epoch (Voter.lastVoted),
// so a balance whose FLUX was already accrued this epoch cannot move into a token
// that will accrue again. Everything else is the vulnerable file byte for byte,
// including the Exploit and the attack it runs.
import "../patch/src/test/38186-attacker-can-gain-infinitive-flux-by-repeating-this-attack-i.sol";

// Patch verification for finding 38186 (merge-then-reset double FLUX accrual).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38186-attacker-can-gain-infinitive-flux-by-repeating-this-attack-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract MergeResetDoubleAccrualPatchTest is Test {
    // Same block timestamp as the PoC test and the Playground (anvil_state.json).
    uint256 internal constant START = 1706075008;
    uint256 internal constant BAL = 100_000 ether;

    /// Same attack, patched merge(): merging id1 (already reset this epoch) into id3
    /// reverts, so the whole run() is rolled back and no FLUX is accrued twice.
    function test_patched_exploitBlocked() public {
        vm.warp(START);
        Exploit e = new Exploit();
        VotingEscrow ve = e.veALCX();
        FluxToken flux = e.flux();

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        e.run();

        // Nothing changed: no FLUX accrued or claimed, balances not merged.
        assertEq(flux.balanceOf(address(e)), 0, "no FLUX claimed");
        assertEq(flux.unclaimedFlux(1) + flux.unclaimedFlux(2) + flux.unclaimedFlux(3), 0, "no FLUX accrued");
        assertEq(ve.balanceOf(3), BAL, "id3 balance not inflated");
        assertEq(ve.balanceOf(1), BAL, "id1 balance kept");
    }

    function _deploy() internal returns (VotingEscrow ve, FluxToken flux, Voter voter) {
        flux = new FluxToken();
        ve = new VotingEscrow();
        voter = new Voter(ve, flux);
        ve.setVoter(address(voter));
        flux.setVoter(address(voter));
        flux.setVeALCX(address(ve));
        for (uint256 id = 1; id <= 3; id++) {
            ve.setBalance(id, BAL);
            flux.setOwner(id, address(this));
        }
    }

    /// Honest merges still work: positions that have not voted/reset this epoch can be
    /// merged, and the merged position accrues FLUX exactly once for the combined balance.
    function test_patched_mergeBeforeResetAccruesOnce() public {
        vm.warp(START);
        (VotingEscrow ve, FluxToken flux, Voter voter) = _deploy();

        ve.merge(1, 3);
        ve.merge(2, 3);
        assertEq(ve.balanceOf(3), 3 * BAL, "id3 holds the combined balance");

        voter.reset(3);
        assertEq(flux.unclaimedFlux(3), 3 * BAL, "combined balance accrues once");

        flux.claimFlux(3, flux.unclaimedFlux(3));
        assertEq(flux.balanceOf(address(this)), 3 * BAL, "honest total: 300,000 FLUX");
    }

    /// A position that reset this epoch can be merged again from the next epoch on;
    /// the destination then accrues the merged balance once in that new epoch.
    function test_patched_mergeAllowedNextEpoch() public {
        vm.warp(START);
        (VotingEscrow ve, FluxToken flux, Voter voter) = _deploy();

        voter.reset(1);
        assertEq(flux.unclaimedFlux(1), BAL, "id1 accrued once this epoch");

        vm.expectRevert(bytes("TOKEN_ALREADY_VOTED_THIS_EPOCH"));
        ve.merge(1, 3);

        vm.warp(START + 2 weeks);
        ve.merge(1, 3);
        assertEq(ve.balanceOf(3), 2 * BAL, "merge works in the next epoch");

        voter.reset(3);
        assertEq(flux.unclaimedFlux(3), 2 * BAL, "id3 accrues the merged balance once, in the new epoch");
    }
}
