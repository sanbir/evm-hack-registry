// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// SessionManager.startAndRevealGameQuestion() refuses to start a game whose session
// strategy has no XP tiers, reverting with XpTiersNotSet(gameId) - the check Majority
// Games shipped in engage-protocol commit 65727de. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti.sol";

// Patch verification for finding 65378 (game can start without XP tiers, so the
// ProportionalToXP prize pool becomes unclaimable once the game has concluded).
// The control (the prize pool is locked on the original code) is the PoC's own test,
// test/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti_exp.sol.
//
// Run offline: cd 65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti_exp && forge test --offline -vv
contract XPTiersLockPatchTest is Test {
    uint256 constant FEE = 10 ether;

    /// Same attack, patched SessionManager: the start without XP tiers reverts, so the
    /// game never leaves Created and no prize pool is ever locked in a concluded game.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SessionManager sm = e.sm();
        MockToken tok = e.tok();

        vm.expectRevert(abi.encodeWithSelector(SessionManager.XpTiersNotSet.selector, uint256(1)));
        e.run();

        // The whole run is rolled back: no game, no locked pool, no concluded state.
        assertEq(sm.nextGameId(), 1, "no game created");
        assertEq(tok.balanceOf(address(sm)), 0, "nothing locked in SessionManager");
        assertEq(uint256(sm.getSessionState(1)), uint256(SessionManager.SessionState.Created), "never Ongoing/Concluded");
        assertEq(e.session().getWinners(1).length, 0, "no results recorded");
    }

    /// The same steps run one by one: the start without tiers is refused while the game
    /// stays in Created, so the creator can still set the tiers; the game then runs to the
    /// end and the winner claims the whole 10 USDC prize pool.
    function test_patched_tiersStillSettableAndWinnerClaims() public {
        MockToken tok = new MockToken();
        SessionManager sm = new SessionManager();
        DefaultSession session = new DefaultSession(address(sm));
        ProportionalToXPReward rewards = new ProportionalToXPReward(address(sm), address(session));
        Player player = new Player(tok, sm);

        uint256 gameId = sm.createGame(FEE, address(tok), address(session), address(rewards));
        rewards.setNumberOfWinners(gameId, 1);
        tok.mint(address(player), FEE);
        player.fundAndJoin(gameId, FEE);
        assertEq(tok.balanceOf(address(sm)), FEE, "ticket paid into the pool");

        // Fix: the creator forgot the XP tiers, so the game cannot start.
        vm.expectRevert(abi.encodeWithSelector(SessionManager.XpTiersNotSet.selector, gameId));
        sm.startAndRevealGameQuestion(gameId);
        assertEq(uint256(sm.getSessionState(gameId)), uint256(SessionManager.SessionState.Created), "still Created");

        // Still in Created, so the tiers can be set now (this test contract is the creator).
        uint256[] memory tiers = new uint256[](2);
        tiers[0] = 100;
        tiers[1] = 1;
        session.setXPTiers(gameId, tiers);

        sm.startAndRevealGameQuestion(gameId);
        assertEq(uint256(sm.getSessionState(gameId)), uint256(SessionManager.SessionState.Ongoing), "started");

        sm.endGame(gameId);
        address[] memory w = new address[](1);
        w[0] = address(player);
        bool[] memory correct = new bool[](1);
        correct[0] = true;
        session.recordResults(gameId, w, correct);
        assertEq(session.userXP(gameId, address(player)), 100, "winner earns tier-0 XP");
        sm.concludeGame(gameId);

        assertTrue(player.tryClaim(gameId, 0), "claim succeeds");
        assertEq(tok.balanceOf(address(player)), FEE, "winner receives the full 10 USDC pool");
        assertEq(tok.balanceOf(address(sm)), 0, "nothing left locked");
        assertTrue(sm.hasClaimed(gameId, address(player)), "claim recorded");
    }
}
