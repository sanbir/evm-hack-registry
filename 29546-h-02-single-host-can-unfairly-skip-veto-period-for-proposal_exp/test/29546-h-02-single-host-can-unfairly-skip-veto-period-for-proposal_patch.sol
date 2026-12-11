// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../patch/src/test/29546-h-02-single-host-can-unfairly-skip-veto-period-for-proposal.sol";

/*//////////////////////////////////////////////////////////////
    Patched Party governance (H-02, #29546): abdicateHost can only burn
    host status, never transfer it (Party's shipped fix).

    - test_patched_exploitBlocked: the same Exploit (accept, abdicate to an
      alt wallet, accept again) reverts at abdicateHost; the proposal stays
      Passed with 1 of 2 host accepts.
    - test_patched_bothHostsMustAccept: honest flow — the veto period is
      skipped only once both real hosts accept.
    - test_patched_burnHostStatusStillWorks: a host can still give up host
      status (abdicateHost(address(0))), and a transfer to a fresh address
      reverts without changing any host state.

    The control (attack succeeds on the original code) is the PoC's own
    test/29546-..._exp.sol (test_exploit, test_maliciousHost_standalone).
//////////////////////////////////////////////////////////////*/
contract SkipVetoPeriodPatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PartyGovernance game = e.game();
        uint256 id = e.PROPOSAL_ID();
        address aliceAlt = address(e.aliceAlt());

        // Same attack, same contract: run() now reverts at abdicateHost.
        vm.expectRevert(PartyGovernance.InvalidNewHostError.selector);
        e.run();

        // Harm did not happen: everything run() did was rolled back, the
        // proposal never reached Ready, and host status never moved.
        assertEq(uint8(game.proposalStatus(id)), uint8(PartyGovernance.ProposalStatus.Invalid), "run() rolled back");
        assertEq(game.numHostsAccepted(id), 0, "no host accepts recorded");
        assertTrue(game.isHost(address(e)), "Alice is still the host");
        assertFalse(game.isHost(aliceAlt), "alt wallet never became a host");
        assertEq(game.numHosts(), 2);

        // Step by step, as the attacker would do it in separate txs: the
        // first accept counts, the transfer reverts, the proposal stays Passed.
        vm.startPrank(address(e));
        game.propose(id);
        game.accept(id);
        vm.expectRevert(PartyGovernance.InvalidNewHostError.selector);
        game.abdicateHost(aliceAlt);
        vm.stopPrank();

        vm.expectRevert(bytes("not a host"));
        AliceAltWallet(aliceAlt).acceptAsAlt(game, id);

        assertEq(game.numHostsAccepted(id), 1, "still 1 of 2 host accepts");
        assertEq(uint8(game.proposalStatus(id)), uint8(PartyGovernance.ProposalStatus.Passed), "veto period still active");
        assertFalse(game.hostAccepted(id, address(e.bob())), "Bob has not accepted");
    }

    function test_patched_bothHostsMustAccept() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 proposalId = 1;

        PartyGovernance game = new PartyGovernance(alice, bob);
        game.propose(proposalId);

        vm.prank(alice);
        game.accept(proposalId);
        assertEq(uint8(game.proposalStatus(proposalId)), uint8(PartyGovernance.ProposalStatus.Passed), "1/2: still Passed");

        vm.prank(bob);
        game.accept(proposalId);
        assertEq(game.numHostsAccepted(proposalId), 2);
        assertEq(uint8(game.proposalStatus(proposalId)), uint8(PartyGovernance.ProposalStatus.Ready), "2/2: Ready");
    }

    function test_patched_burnHostStatusStillWorks() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address aliceAltWallet = makeAddr("aliceAltWallet");

        PartyGovernance game = new PartyGovernance(alice, bob);

        // Transfer to a fresh address is rejected and changes nothing.
        vm.prank(alice);
        vm.expectRevert(PartyGovernance.InvalidNewHostError.selector);
        game.abdicateHost(aliceAltWallet);
        assertTrue(game.isHost(alice));
        assertFalse(game.isHost(aliceAltWallet));
        assertEq(game.numHosts(), 2);

        // Burning host status still works.
        vm.prank(alice);
        game.abdicateHost(address(0));
        assertFalse(game.isHost(alice));
        assertEq(game.numHosts(), 1);

        // Alice can no longer act as a host; Bob, the only host, can.
        game.propose(7);
        vm.prank(alice);
        vm.expectRevert(bytes("not a host"));
        game.accept(7);
        vm.prank(bob);
        game.accept(7);
        assertEq(uint8(game.proposalStatus(7)), uint8(PartyGovernance.ProposalStatus.Ready), "sole remaining host accepts");
    }
}
