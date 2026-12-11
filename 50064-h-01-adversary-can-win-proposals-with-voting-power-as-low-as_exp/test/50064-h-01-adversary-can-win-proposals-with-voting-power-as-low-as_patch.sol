// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenGovernor sets the quorum
// numerator to 25 (25 / 100 = the documented 25% quorum) instead of 4. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as.sol";

// Patch verification for finding 50064 (IQ AI H-01, 4% quorum instead of 25%).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as_exp.sol.
//
// Run offline: forge test --offline -vv
contract LowQuorumPatchTest is Test {
    uint256 constant SUPPLY = 100_000_000 ether;

    /// Same attack, patched governor: quorum is 25M (25%), so the run's precondition
    /// "4% of supply meets quorum" fails and nothing is executed.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VictimAgent agent = exploit.agent();
        TokenGovernor governor = exploit.governor();
        assertEq(governor.quorum(0), (SUPPLY * 25) / 100, "quorum is 25%");

        vm.expectRevert(bytes("quorum is 4%"));
        exploit.run();

        assertFalse(agent.taken(), "agent not taken over");
        assertEq(governor.proposalCount(), 0, "no proposal created");
        emit log_named_uint("quorum (patched)", governor.quorum(0));
    }

    /// The attack's own steps without the PoC's precondition checks: the attacker
    /// self-delegates 4% of supply, proposes the takeover and votes; execute() now
    /// reverts with "quorum" because 4M < 25M.
    function test_patched_fourPercentCannotExecuteTakeover() public {
        (VotesToken token, VictimAgent agent, TokenGovernor governor) = _deploy();
        Attacker attacker = new Attacker();
        attacker.init(token, governor);
        token.transfer(address(attacker), (SUPPLY * 4) / 100);
        attacker.selfDelegate();
        assertEq(token.getVotes(address(attacker)), 4_000_000 ether, "attacker has 4%");

        uint256 id = attacker.proposeTakeover(address(agent));
        vm.expectRevert(bytes("quorum"));
        attacker.voteAndExecute(id);

        assertFalse(agent.taken(), "agent not taken over");
        (,,,, uint256 forVotes, bool executed) = governor.proposals(id);
        assertEq(forVotes, 0, "vote rolled back with execute");
        assertFalse(executed, "proposal not executed");
    }

    /// Governance still works: a holder with exactly 25% of supply meets quorum and
    /// executes the proposal.
    function test_patched_quarterOfSupplyStillExecutes() public {
        (VotesToken token, VictimAgent agent, TokenGovernor governor) = _deploy();
        Attacker voter = new Attacker();
        voter.init(token, governor);
        token.transfer(address(voter), (SUPPLY * 25) / 100);
        voter.selfDelegate();

        uint256 id = voter.proposeTakeover(address(agent));
        voter.voteAndExecute(id);

        assertTrue(agent.taken(), "proposal executed at 25%");
        (,,,, uint256 forVotes, bool executed) = governor.proposals(id);
        assertEq(forVotes, 25_000_000 ether, "25M for votes");
        assertTrue(executed, "executed");
    }

    function _deploy() internal returns (VotesToken token, VictimAgent agent, TokenGovernor governor) {
        token = new VotesToken();
        agent = new VictimAgent();
        governor = new TokenGovernor(token, agent);
        token.mint(address(this), SUPPLY);
        assertEq(governor.quorum(0), 25_000_000 ether, "quorum is 25M");
    }
}
