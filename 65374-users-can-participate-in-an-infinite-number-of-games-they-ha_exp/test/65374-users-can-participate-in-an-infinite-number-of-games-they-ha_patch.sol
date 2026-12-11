// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SessionManager.commitReaction()
// now requires the question to belong to the game the caller joined
// (gameOfQuestion[_questionId] == _gameId), as Majority shipped in commit 62cafca.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/65374-users-can-participate-in-an-infinite-number-of-games-they-ha.sol";

/// The attack's steps on the patched SessionManager with the cross-game commit caught, so
/// the state after the rejected commit can be observed.
contract PatchedScenario {
    MockToken public tok;
    PromptStrategy public prompt;
    SessionManager public sm;
    Victim public victim;
    FreeRider public attacker;

    uint256 public constant PAID_FEE = 10 ether;
    uint256 public constant FREE_GAME = 1;
    uint256 public constant PAID_GAME = 2;

    bool public crossCommitAccepted;
    bytes public crossCommitRevert;

    constructor() {
        tok = new MockToken();
        prompt = new PromptStrategy();
        sm = new SessionManager(prompt);
        victim = new Victim(tok, sm);
        attacker = new FreeRider(sm, tok);
    }

    function attempt() external {
        sm.createGame(0, address(tok));
        sm.createGame(PAID_FEE, address(tok));
        tok.mint(address(victim), PAID_FEE);
        victim.fundAndJoin(PAID_GAME, PAID_FEE);
        sm.startGame(FREE_GAME);
        sm.startGame(PAID_GAME);

        attacker.joinFree(FREE_GAME);
        try attacker.freeRideCommit(FREE_GAME, sm.questionOfGame(PAID_GAME), keccak256("free-ride")) {
            crossCommitAccepted = true;
        } catch (bytes memory reason) {
            crossCommitRevert = reason;
        }
    }
}

/// An honest player for the functionality test: joins a game and commits on its question.
contract Player {
    function join(SessionManager sm, MockToken tok, uint256 gameId, uint256 fee) external {
        if (fee > 0) tok.approve(address(sm), fee);
        sm.joinGame(gameId);
    }

    function commit(SessionManager sm, uint256 gameId, uint256 questionId, bytes32 c) external {
        sm.commitReaction(gameId, questionId, c);
    }

    function claim(SessionManager sm, uint256 gameId) external {
        sm.claimRewards(gameId, 0);
    }
}

// Patch verification for finding 65374 (Majority Protocol: commitReaction does not bind
// questionId to gameId). The control (the attack succeeds on the original code) is the
// PoC's own test, test/65374-users-can-participate-in-an-infinite-number-of-games-they-ha_exp.sol.
//
// Run offline: cd 65374-users-can-participate-in-an-infinite-number-of-games-they-ha_exp && forge test --offline -vv
contract Finding65374PatchTest is Test {
    uint256 constant PAID_FEE = 10 ether;

    /// Same Exploit, patched SessionManager: the cross-game commit (free game 1, paid
    /// question 2) reverts InvalidSessionIdForQuestion(2, 2, 1) and the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken tok = e.tok();
        SessionManager sm = e.sm();
        address attacker = address(e.attacker());

        vm.expectRevert(abi.encodeWithSelector(SessionManager.InvalidSessionIdForQuestion.selector, 2, 2, 1));
        e.run();

        // The harm did not happen: the free-rider holds no USDC and committed to nothing.
        assertEq(tok.balanceOf(attacker), 0, "free-rider claimed nothing");
        assertFalse(e.prompt().hasCommitted(2, attacker), "no reaction on the paid question");
        assertFalse(sm.hasClaimed(e.PAID_GAME(), attacker), "no claim recorded");
        console2.log("free-rider USDC after blocked run", tok.balanceOf(attacker));
    }

    /// The attack's steps with the cross-game commit caught: it is rejected, the free-rider
    /// has no reaction on the paid question, and the paid pool keeps the victim's 10 USDC.
    function test_patched_crossGameCommitRejected() public {
        PatchedScenario s = new PatchedScenario();
        s.attempt();

        uint256 paidQ = s.sm().questionOfGame(s.PAID_GAME());
        assertFalse(s.crossCommitAccepted(), "cross-game commit rejected");
        assertEq(
            s.crossCommitRevert(),
            abi.encodeWithSelector(SessionManager.InvalidSessionIdForQuestion.selector, paidQ, s.PAID_GAME(), s.FREE_GAME()),
            "InvalidSessionIdForQuestion"
        );
        assertFalse(s.prompt().hasCommitted(paidQ, address(s.attacker())), "no reaction on the paid question");
        assertFalse(s.sm().contestants(s.PAID_GAME(), address(s.attacker())), "never joined the paid game");
        assertEq(s.tok().balanceOf(address(s.sm())), PAID_FEE, "paid pool keeps 10 USDC");
        assertEq(s.tok().balanceOf(address(s.attacker())), 0, "free-rider holds nothing");
        console2.log("paid pool after rejected commit", s.tok().balanceOf(address(s.sm())));
    }

    /// Honest flows still work: a free-game player commits on the free game's question, a
    /// paying player commits on the paid game's question, wins, and claims the 10 USDC pool.
    function test_patched_commitOwnGameAndClaimStillWork() public {
        MockToken tok = new MockToken();
        PromptStrategy prompt = new PromptStrategy();
        SessionManager sm = new SessionManager(prompt);
        Player free = new Player();
        Player paid = new Player();

        uint256 freeGame = sm.createGame(0, address(tok));
        uint256 paidGame = sm.createGame(PAID_FEE, address(tok));
        tok.mint(address(paid), PAID_FEE);

        free.join(sm, tok, freeGame, 0);
        paid.join(sm, tok, paidGame, PAID_FEE);
        assertEq(tok.balanceOf(address(sm)), PAID_FEE, "entry fee collected");

        sm.startGame(freeGame);
        sm.startGame(paidGame);
        uint256 freeQ = sm.questionOfGame(freeGame);
        uint256 paidQ = sm.questionOfGame(paidGame);

        free.commit(sm, freeGame, freeQ, keccak256("free-answer"));
        paid.commit(sm, paidGame, paidQ, keccak256("paid-answer"));
        assertTrue(prompt.hasCommitted(freeQ, address(free)), "free player committed on own question");
        assertTrue(prompt.hasCommitted(paidQ, address(paid)), "paid player committed on own question");

        // A second commit on the same question is still rejected by the strategy.
        vm.expectRevert(
            abi.encodeWithSelector(PromptStrategy.AnswerAlreadyCommitted.selector, address(paid), paidGame, paidQ)
        );
        paid.commit(sm, paidGame, paidQ, keccak256("again"));

        address[] memory w = new address[](1);
        w[0] = address(paid);
        sm.concludeWithWinners(paidGame, w);
        paid.claim(sm, paidGame);
        assertEq(tok.balanceOf(address(paid)), PAID_FEE, "paying winner claims the 10 USDC pool");
        assertEq(tok.balanceOf(address(sm)), 0, "pool paid out");
        console2.log("paying winner claimed", tok.balanceOf(address(paid)));
    }
}
