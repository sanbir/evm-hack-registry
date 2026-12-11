# Majority Protocol — free cross-game participation via unbound questionId

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65374-users-can-participate-in-an-infinite-number-of-games-they-ha.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · sector/gaming · severity/high · genome: broken-logic · reward-theft · timestamp-dependence

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — join one free game, play infinite paid games without entry fees, still win and claim prizes |
| **Protocol** | Majority Protocol |
| **Bug class** | Missing gameId↔questionId binding in commitReaction |
| **Finding** | Cyfrin (Dacian) · #65374 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65374-users-can-participate-in-an-infinite-number-of-games-they-ha.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`commitReaction` only checks the caller joined `_gameId`, then forwards an arbitrary `_questionId` to the prompt strategy. Reactions are stored by `questionId` alone, so a free-game member can answer paid-game questions and claim winnings without paying that game's fee.

**HARM:** free-rider claims the paid game's entire prize pool (10 USDC).

---

## Root cause

No validation that `_questionId` belongs to `_gameId` in SessionManager or the strategy.

## Preconditions

At least one free/cheap game the attacker can join, and a funded paid game with a revealed question.

## Attack walkthrough

1. Create free game + paid game; victim funds paid game.
2. Attacker joins free game only.
3. Attacker `commitReaction(freeGameId, paidQuestionId, commit)` succeeds.
4. Attacker is ranked winner of the paid game and claims the pool.

## Diagrams

```mermaid
sequenceDiagram
    participant A as FreeRider
    participant SM as SessionManager
    participant P as PromptStrategy
    participant Pool as PaidGamePool
    A->>SM: joinGame free only
    A->>SM: commitReaction freeId paidQ
    SM->>P: commitReaction no game bind
    Note over P: reaction keyed by questionId
    A->>SM: claimRewards paid game
    SM-->>A: prize pool drained
```

## Impact

Permanent bypass of all entry fees while remaining eligible to win and claim.

## Fix

**Require the reacted-to question to belong to the game the caller joined.**
`SessionManager.commitReaction()` now checks `gameOfQuestion[_questionId] == _gameId` right after
the membership check and reverts `InvalidSessionIdForQuestion` otherwise. Nothing else changes: the
storage layout, the external interface, the prompt strategy and the join/claim paths are untouched,
and the new error is declared on a blank line so no line number moves. This is the check Majority
shipped in [commit 62cafca](https://github.com/Majority-Protocol/majority-protocol/commit/62cafcafd1bfbdb73809d0cd01c746e3586183b9).

```diff
-    mapping(uint256 => uint256) public gameOfQuestion; // reverse (for fix comparison only)
+    mapping(uint256 => uint256) public gameOfQuestion; // questionId => gameId (the game the question belongs to)
 ...
     error NotJoined(address player, uint256 gameId);
-
+    error InvalidSessionIdForQuestion(uint256 questionId, uint256 expectedSessionId, uint256 actualSessionId);
 ...
-    /// @dev Verbatim-shape SessionManager.commitReaction — only checks join on _gameId.
+    /// @dev SessionManager.commitReaction — checks join on _gameId and that _questionId belongs to _gameId.
     function commitReaction(uint256 _gameId, uint256 _questionId, bytes32 _commit) external {
         require(games[_gameId].state == SessionState.Ongoing, "not ongoing");
         require(contestants[_gameId][msg.sender], NotJoined(msg.sender, _gameId));
-        // FIX: require(gameOfQuestion[_questionId] == _gameId, "question not in game");
+        require(gameOfQuestion[_questionId] == _gameId, InvalidSessionIdForQuestion(_questionId, gameOfQuestion[_questionId], _gameId)); // FIX: the question must belong to _gameId
         prompt.commitReaction(_gameId, _questionId, _commit, msg.sender);
     }
```

**Why it stops the exploit.** The attack joins the free game 1 and then calls
`commitReaction(1, 2, commit)` with the paid game's question 2. The membership check still passes
(the FreeRider is a contestant of game 1), but `gameOfQuestion[2]` is 2, not 1, so the call reverts
`InvalidSessionIdForQuestion(2, 2, 1)` before the prompt strategy stores a reaction. Without a
reaction on the paid question the FreeRider has nothing to be ranked on in game 2; the revert rolls
back the whole run, so it claims 0 of the 10 USDC the victim paid in. With the commit caught, the
paid pool still holds the victim's 10 USDC.

**Provenance.** Cyfrin recommended validating, on every game action, that the caller joined the game
and that the `questionId` belongs to the `gameId`. Majority fixed it in three commits:
[62cafca](https://github.com/Majority-Protocol/majority-protocol/commit/62cafcafd1bfbdb73809d0cd01c746e3586183b9)
stores the game id with each question (`questionCommitment[q].sessionId`) and makes `commitReaction`
and `revealReactions` require it to equal `_gameId`;
[01d5cc2](https://github.com/Majority-Protocol/majority-protocol/commit/01d5cc27f9ce72f0666083a2e37959c61ba58649)
moves the membership check into an `onlyJoined` modifier, also on `claimRewards`;
[f0e77f9](https://github.com/Majority-Protocol/majority-protocol/commit/f0e77f97da55310d8cb8c0a04096f5d3ef480b55)
makes `revealReactions` check every question, not only the first. The reduction has no reveal step
and already records each question's game in `gameOfQuestion`, so the patch applies the
`commitReaction` check from 62cafca using that mapping. The reduction's `claimRewards` takes its
winners from `concludeWithWinners` and has no membership check (the audited code had one), so the
patch tests show the harm is blocked at the commit, where the real fix blocks it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65374-users-can-participate-in-an-infinite-number-of-games-they-ha.sol](patch/src/test/65374-users-can-participate-in-an-infinite-number-of-games-they-ha.sol);
[test/65374-users-can-participate-in-an-infinite-number-of-games-they-ha_patch.sol](test/65374-users-can-participate-in-an-infinite-number-of-games-they-ha_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/65374-users-can-participate-in-an-infinite-number-of-games-they-ha_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the FreeRider commits on the paid question without joining game 2 and claims its 10 USDC pool; the pool is left at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `InvalidSessionIdForQuestion(2, 2, 1)`; the FreeRider holds 0 USDC, has no reaction on question 2 and no claim |
| `test_patched_crossGameCommitRejected` (attack steps, commit caught) | PASS: the cross-game commit is rejected, the FreeRider never joined game 2, and the paid pool keeps the victim's 10 USDC |
| `test_patched_commitOwnGameAndClaimStillWork` (functionality) | PASS: players commit on their own game's question, a second commit is still rejected, and the paying winner claims the 10 USDC pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed SessionManager. "Go to the fix" stops on the new check in
`commitReaction`, which reverts because question 2 belongs to game 2, not to the free game 1.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65374-users-can-participate-in-an-infinite-number-of-games-they-ha.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md
- Reduced source provenance: Engage-Protocol/engage-protocol @ cca0cb3; fixed in 62cafca / 01d5cc2 / f0e77f9
