// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FixedRanksReward exposes
// rewardsConfigured(), and SessionManager.startAndRevealGameQuestion() reverts with
// RewardsNotConfigured until the game's ranked rewards are set, the fix Majority Games
// shipped in Engage-Protocol/engage-protocol a2e353e + 96d5fbe. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of.sol";

// Patch verification for finding 65377 (game starts without ranked rewards, prize pool locked).
// The control (the pool gets locked on the original code) is the PoC's own test,
// test/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of_exp.sol.
//
// Run offline: forge test --offline -vv
contract RankedRewardsLockPatchTest is Test {
    uint256 constant FEE = 10 ether;
    uint256 constant GAME_ID = 1;

    /// Same attack, patched SessionManager: the game cannot be started while its ranked
    /// rewards are unset, so it never reaches Concluded with an unpayable prize pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken tok = e.tok();
        SessionManager sm = e.sm();
        FixedRanksReward rewards = e.rewards();
        Player player = e.player();

        vm.expectRevert(abi.encodeWithSelector(SessionManager.RewardsNotConfigured.selector, GAME_ID));
        e.run();

        // Replay the same steps one by one: create without ranks, the winner pays in.
        sm.createGame(FEE, address(tok), address(rewards));
        tok.mint(address(player), FEE);
        player.fundAndJoin(GAME_ID, FEE);
        assertEq(tok.balanceOf(address(sm)), FEE, "pool funded");

        // The start that locked the pool on the original code now reverts.
        vm.expectRevert(abi.encodeWithSelector(SessionManager.RewardsNotConfigured.selector, GAME_ID));
        sm.startAndRevealGameQuestion(GAME_ID);

        // The game is still Created, so the ranks can still be set: nothing is locked.
        assertEq(uint256(sm.getSessionState(GAME_ID)), uint256(SessionManager.SessionState.Created), "still Created");
        assertFalse(rewards.rewardsConfigured(GAME_ID), "ranks not set yet");
        uint256[] memory ranks = new uint256[](1);
        ranks[0] = 10_000;
        rewards.setRankedRewards(GAME_ID, ranks);
        assertTrue(rewards.rewardsConfigured(GAME_ID), "ranks now set");

        // ...and the winner is paid the whole pool once the game runs.
        sm.startAndRevealGameQuestion(GAME_ID);
        sm.endGame(GAME_ID);
        address[] memory w = new address[](1);
        w[0] = address(player);
        sm.concludeGame(GAME_ID, w);
        assertTrue(player.tryClaim(GAME_ID, 0), "claim succeeds");
        assertEq(tok.balanceOf(address(player)), FEE, "winner paid 10 USDC");
        assertEq(tok.balanceOf(address(sm)), 0, "nothing left locked");
    }

    /// Honest flow: ranks set while Created, two players pay in, the winner is paid the pool.
    function test_patched_configuredGamePaysWinner() public {
        MockToken tok = new MockToken();
        SessionManager sm = new SessionManager();
        FixedRanksReward rewards = new FixedRanksReward(address(sm));
        Player p1 = new Player(tok, sm);
        Player p2 = new Player(tok, sm);

        sm.createGame(FEE, address(tok), address(rewards));
        uint256[] memory ranks = new uint256[](1);
        ranks[0] = 10_000;
        rewards.setRankedRewards(GAME_ID, ranks);

        tok.mint(address(p1), FEE);
        tok.mint(address(p2), FEE);
        p1.fundAndJoin(GAME_ID, FEE);
        p2.fundAndJoin(GAME_ID, FEE);

        sm.startAndRevealGameQuestion(GAME_ID);
        assertEq(uint256(sm.getSessionState(GAME_ID)), uint256(SessionManager.SessionState.Ongoing), "started");
        sm.endGame(GAME_ID);
        address[] memory w = new address[](1);
        w[0] = address(p1);
        sm.concludeGame(GAME_ID, w);

        assertFalse(p2.tryClaim(GAME_ID, 0), "loser cannot claim");
        assertTrue(p1.tryClaim(GAME_ID, 0), "winner claims");
        assertEq(tok.balanceOf(address(p1)), 2 * FEE, "winner paid the 20 USDC pool");
        assertEq(tok.balanceOf(address(sm)), 0, "pool paid out");
    }
}
