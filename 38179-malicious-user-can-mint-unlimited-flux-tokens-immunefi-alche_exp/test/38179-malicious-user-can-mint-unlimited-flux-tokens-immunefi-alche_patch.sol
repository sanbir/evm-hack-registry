// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.reset()
// records the epoch of each token's flux claim and refuses a second claim in the
// same epoch (the real Voter.reset()'s onlyNewEpoch guard), and merge() refuses to
// merge a token that already claimed its flux this epoch (the check Immunefi
// reports on this bug recommend: `lastVoted(_from)` must be before the current
// epoch). Everything else, including the Exploit and the attack it runs, is
// byte-for-byte the vulnerable file.
import "../patch/src/test/38179-malicious-user-can-mint-unlimited-flux-tokens-immunefi-alche.sol";

// Patch verification for finding 38179 (Alchemix: unlimited FLUX via reset -> merge -> reset).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38179-malicious-user-can-mint-unlimited-flux-tokens-immunefi-alche_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnlimitedFluxMintPatchTest is Test {
    /// Same attack, patched VotingEscrow: merge(tokenId1, tokenId2) reverts because
    /// tokenId1 already claimed its flux this epoch, so the whole run() rolls back and
    /// no flux is minted beyond the fair amount (here: none at all).
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluxToken flux = e.flux();
        VotingEscrow ve = e.ve();

        vm.expectRevert(bytes("token already reset this epoch"));
        e.run();

        // The attack transaction rolled back completely: no locks, no flux.
        assertEq(ve.nextTokenId(), 1, "no lock was created");
        assertEq(flux.unclaimedFlux(1), 0, "tokenId1 has no flux");
        assertEq(flux.unclaimedFlux(2), 0, "tokenId2 has no 201 flux");
        console.log("patched run(): reverted at merge(); unclaimed flux tokenId2 =", flux.unclaimedFlux(2));
    }

    /// The step-by-step attack from the finding, outside the Exploit contract: the first
    /// reset is honoured (100 flux), the merge of the already-reset token is refused, and
    /// resetting the same token twice in one epoch is refused too.
    function test_patched_resetMergeResetRefusedStepByStep() public {
        FluxToken flux = new FluxToken();
        VotingEscrow ve = new VotingEscrow(flux);
        uint256 id1 = ve.createLock(100 ether);
        uint256 id2 = ve.createLock(1 ether);

        ve.reset(id1);
        assertEq(flux.unclaimedFlux(id1), 100 ether, "honest claim for tokenId1");

        vm.expectRevert(bytes("token already reset this epoch"));
        ve.merge(id1, id2);

        vm.expectRevert(bytes("token already reset this epoch"));
        ve.reset(id1);

        ve.reset(id2);
        uint256 total = flux.unclaimedFlux(id1) + flux.unclaimedFlux(id2);
        assertEq(total, 101 ether, "fair total 100 + 1, not 201");
        console.log("patched step-by-step: total flux for the epoch =", total / 1 ether);
    }

    /// Honest use still works: one reset per token per epoch gives the fair 101; merging a
    /// token that has not claimed this epoch is allowed and the merged token claims once.
    function test_patched_resetAndMergeStillWork() public {
        FluxToken flux = new FluxToken();
        VotingEscrow ve = new VotingEscrow(flux);

        uint256 a = ve.createLock(100 ether);
        uint256 b = ve.createLock(1 ether);
        ve.reset(a);
        ve.reset(b);
        assertEq(flux.unclaimedFlux(a) + flux.unclaimedFlux(b), 101 ether, "one reset each: 100 + 1");

        uint256 c = ve.createLock(100 ether);
        uint256 d = ve.createLock(1 ether);
        ve.merge(c, d); // c never claimed this epoch: allowed
        assertEq(ve.value(d), 101 ether, "merged value");
        assertEq(ve.owner(c), address(0), "merged-away token burned");
        ve.reset(d);
        assertEq(flux.unclaimedFlux(d), 101 ether, "merged token claims its 101 once");
    }

    /// In the next epoch a token that claimed last epoch can be merged and the merged
    /// token claims for the new epoch: the guard only blocks the same-epoch double count.
    function test_patched_nextEpochMergeAndResetWork() public {
        vm.warp(1_700_000_000);
        FluxToken flux = new FluxToken();
        VotingEscrow ve = new VotingEscrow(flux);
        uint256 id1 = ve.createLock(100 ether);
        uint256 id2 = ve.createLock(1 ether);

        ve.reset(id1); // epoch N: +100

        vm.warp(block.timestamp + ve.EPOCH());
        ve.merge(id1, id2); // allowed: id1's claim was in epoch N
        ve.reset(id2); // epoch N+1: +101 for value 101
        assertEq(flux.unclaimedFlux(id2), 201 ether, "100 (epoch N) + 101 (epoch N+1)");

        vm.expectRevert(bytes("token already reset this epoch"));
        ve.reset(id2);
    }
}
