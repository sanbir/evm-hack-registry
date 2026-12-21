// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): stake() calls
// _delegate(receiver, delegatee) only when sender == receiver, the Code4rena
// H-02 recommendation. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/61823-h-02-anybody-can-control-a-users-delegate-by-calling-agentve.sol";

// Patch verification for finding 61823 (AgentVeToken.stake delegate hijack).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61823-h-02-anybody-can-control-a-users-delegate-by-calling-agentve_exp.sol.
//
// Run offline: forge test --offline -vv
contract AgentVeTokenDelegateHijackPatchTest is Test {
    /// Same attack, patched AgentVeToken: the 1-wei stake for the whale no longer
    /// rewrites the whale's delegate, so run()'s hijack assertion reverts and the
    /// whale keeps its voting power.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AgentVeToken ve = e.ve();
        address whale = e.whaleAddr();
        address attacker = e.attackerAddr();

        assertEq(ve.delegates(whale), whale, "setup: whale self-delegated");
        assertEq(ve.getVotes(whale), e.WHALE_STAKE(), "setup: whale holds 1e18 votes");
        assertEq(ve.getVotes(attacker), 0, "setup: attacker has no votes");

        vm.expectRevert(bytes("delegate not hijacked"));
        e.run();

        // The reverted run() rolls back the 1-wei stake as well.
        assertEq(ve.delegates(whale), whale, "whale delegate unchanged");
        assertEq(ve.getVotes(whale), e.WHALE_STAKE(), "whale still controls its votes");
        assertEq(ve.getVotes(attacker), 0, "attacker captured nothing");
        assertEq(ve.balanceOf(whale), e.WHALE_STAKE(), "whale veToken balance unchanged");
    }

    /// Honest self-stake still auto-delegates, and a third-party stake can mint
    /// to a holder without rewriting that holder's delegate.
    function test_patched_selfStakeAndThirdPartyMintStillWork() public {
        MockLPToken lp = new MockLPToken();
        MockAgentNft reg = new MockAgentNft();
        AgentVeToken ve = new AgentVeToken(address(lp), address(reg), true);

        address holder = makeAddr("holder");
        address chosenDelegate = makeAddr("chosenDelegate");
        address donor = makeAddr("donor");

        lp.mint(holder, 1e18);
        vm.startPrank(holder);
        lp.approve(address(ve), 1e18);
        ve.stake(1e18, holder, chosenDelegate);
        vm.stopPrank();

        assertEq(ve.delegates(holder), chosenDelegate, "holder set its own delegate");
        assertEq(ve.getVotes(chosenDelegate), 1e18, "votes go where the holder chose");
        assertEq(ve.balanceOf(holder), 1e18, "self-stake minted to the holder");

        lp.mint(donor, 1);
        vm.startPrank(donor);
        lp.approve(address(ve), 1);
        ve.stake(1, holder, donor);
        vm.stopPrank();

        assertEq(ve.balanceOf(holder), 1e18 + 1, "third-party stake still mints to the receiver");
        assertEq(ve.delegates(holder), chosenDelegate, "receiver delegate unchanged");
        assertEq(ve.getVotes(chosenDelegate), 1e18 + 1, "new units follow the existing delegate");
        assertEq(ve.getVotes(donor), 0, "donor did not take the votes");
    }
}
