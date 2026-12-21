// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _initValidatorScore
// writes a base score of 0 instead of _getMaxScore, matching the Code4rena H-05
// recommendation. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al.sol";

// Patch verification for finding 61826 (new validators inherit historic proposal credit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al_exp.sol.
//
// Run offline: forge test --offline -vv
contract ValidatorScorePatchTest is Test {
    /// Same Exploit, patched registry: the new validator starts at score 0, so
    /// run()'s "score mismatch" assertion reverts and no reward is kept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Reward reward = e.reward();
        ValidatorRegistry registry = e.registry();
        address newbie = e.NEW_VALIDATOR();

        vm.expectRevert(bytes("score mismatch"));
        e.run();

        // The reverted run() rolls back proposals, votes, scores and the payout.
        assertEq(registry.totalProposals(1), 0, "proposals rolled back");
        assertEq(registry.validatorScore(1, newbie), 0, "new validator has no score");
        assertEq(reward.balanceOf(newbie), 0, "new validator received no reward");
        assertEq(e.freeRiderScore(), 0, "exploit recorded no free score");
        assertEq(e.activeScore(), 0, "exploit recorded no active score");
    }

    /// Honest scoring still works: votes raise the score, a late validator starts
    /// at 0, and the distributor pays in proportion to recorded participation.
    function test_patched_votesAndRewardsStillWork() public {
        Reward reward = new Reward();
        ValidatorRegistry registry = new ValidatorRegistry();
        Distributor distributor = new Distributor(reward, registry);

        address active = address(0xA11CE);
        address late = address(0xB0B);

        registry.addProposal(1);
        registry.addProposal(1);
        registry.recordVote(1, active);
        registry.addValidator(1, late);

        assertEq(registry.totalProposals(1), 2, "two proposals");
        assertEq(registry.validatorScore(1, active), 1, "active validator keeps the one recorded vote");
        assertEq(registry.validatorScore(1, late), 0, "late validator starts with no historic credit");

        registry.recordVote(1, late);
        assertEq(registry.validatorScore(1, late), 1, "a later vote raises the late validator's score");

        distributor.pay(1, active);
        distributor.pay(1, late);
        assertEq(reward.balanceOf(active), 50, "one of two proposals pays half the 100-unit reward");
        assertEq(reward.balanceOf(late), 50, "the late validator is paid only for the vote it cast");
    }
}
