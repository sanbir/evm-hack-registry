// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy (patch/fix.diff): killWoundedAgents also requires
// agents[index].woundedAt == roundId, the check recommended in Sherlock #21.
// The Exploit and the rest of the file are otherwise the vulnerable source.
import "../patch/src/test/27586-h-1-killwoundedagents-sherlock-looksrare-git.sol";

// Patch verification for Sherlock LooksRare Infiltration H-1 (#27586).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27586-h-1-killwoundedagents-sherlock-looksrare-git_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract KillWoundedAgentsPatchTest is Test {
    /// Same Exploit.run() against the patched game. The round-1 sweep no longer
    /// kills the agent wounded at round 4, so run()'s Dead check reverts and
    /// neither the death nor the heal fee is kept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockLooksToken looks = e.looks();
        Infiltration game = e.game();
        uint256 playerBefore = looks.balanceOf(address(e));
        uint256 gameBefore = looks.balanceOf(address(game));
        assertEq(playerBefore, game.HEAL_COST(), "player funded for one heal");
        assertEq(gameBefore, 0, "game starts with no LOOKS");
        assertEq(e.agentStatus(), uint8(Infiltration.AgentStatus.Active), "agent starts unset");

        vm.expectRevert(bytes("harm not demonstrated: agent survived"));
        e.run();

        assertEq(e.agentStatus(), uint8(Infiltration.AgentStatus.Active), "agent not left Dead");
        assertEq(looks.balanceOf(address(e)), playerBefore, "heal fee not kept from the player");
        assertEq(looks.balanceOf(address(game)), 0, "game did not keep the 100 LOOKS");
        console2.log("player LOOKS after reverted run", looks.balanceOf(address(e)));
        console2.log("game LOOKS after reverted run", looks.balanceOf(address(game)));
        console2.log("agent status after reverted run", e.agentStatus());
    }

    /// Honest play: an unhealed wound still dies on its own sweep, a heal still
    /// costs 100 LOOKS and saves the agent, and a later wound is killed only by
    /// the sweep for that later round.
    function test_patched_killOnlyTheMatchingWound() public {
        MockLooksToken looks = new MockLooksToken();
        Infiltration game = new Infiltration(looks);
        address player = makeAddr("player");
        uint256 healCost = game.HEAL_COST();

        uint256 unhealed = 1;
        game.woundAgent(unhealed);
        uint256[] memory one = new uint256[](1);
        one[0] = unhealed;
        game.killWoundedAgents(1, one);
        (Infiltration.AgentStatus st, uint256 woundedAt) = game.agents(unhealed);
        assertEq(uint8(st), uint8(Infiltration.AgentStatus.Dead), "unhealed round-1 wound still dies");
        assertEq(woundedAt, 1, "woundedAt of the killed agent");

        uint256 id = 7;
        looks.mint(player, healCost);
        game.woundAgent(id);
        game.startNewRound(); // round 2
        game.startNewRound(); // round 3
        vm.prank(player);
        game.heal(id);
        (st, woundedAt) = game.agents(id);
        assertEq(uint8(st), uint8(Infiltration.AgentStatus.Active), "heal restores Active");
        assertEq(woundedAt, 1, "heal does not rewrite woundedAt");
        assertEq(looks.balanceOf(player), 0, "heal fee charged");
        assertEq(looks.balanceOf(address(game)), healCost, "game received 100 LOOKS");

        game.startNewRound(); // round 4, still Active
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        game.killWoundedAgents(1, ids);
        (st, ) = game.agents(id);
        assertEq(uint8(st), uint8(Infiltration.AgentStatus.Active), "healed agent survives the old sweep");

        // Wound the same agent at round 4. The round-1 sweep must miss;
        // the round-4 sweep must kill.
        game.woundAgent(id);
        game.killWoundedAgents(1, ids);
        (st, woundedAt) = game.agents(id);
        assertEq(uint8(st), uint8(Infiltration.AgentStatus.Wounded), "round-1 sweep does not kill a round-4 wound");
        assertEq(woundedAt, 4, "woundedAt is the later round");
        assertEq(looks.balanceOf(address(game)), healCost, "heal fee stays with the game");

        game.killWoundedAgents(4, ids);
        (st, woundedAt) = game.agents(id);
        assertEq(uint8(st), uint8(Infiltration.AgentStatus.Dead), "round-4 sweep kills the open wound");
        assertEq(woundedAt, 4, "woundedAt unchanged by the kill");
        console2.log("heal fee kept by game", looks.balanceOf(address(game)));
        console2.log("agent status after matching sweep", uint256(uint8(st)));
    }
}
