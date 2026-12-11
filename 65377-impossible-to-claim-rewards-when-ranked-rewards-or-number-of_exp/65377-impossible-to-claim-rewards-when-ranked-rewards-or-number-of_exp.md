# Majority Protocol — start without ranked rewards locks prize pool

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · sector/gaming · severity/high · genome: frozen-funds · permanent · reward-accounting

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — prize pool permanently locked if ranked rewards / number of winners never set before start |
| **Protocol** | Majority Protocol |
| **Bug class** | startAndRevealGameQuestion does not require rewardsConfigured |
| **Finding** | Cyfrin (Dacian) · #65377 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`FixedRanksReward.setRankedRewards` (and `ProportionalToXPReward.setNumberOfWinners`) require `Created` state, but the game can start and conclude without them. `claimRewards` then reverts `RankedRewardsNotSet` and tokens cannot be recovered.

**HARM:** 10 USDC prize pool locked in SessionManager forever.

---

## Root cause

No `rewardsConfigured` gate on `startAndRevealGameQuestion`.

## Preconditions

Game created with FixedRanksReward strategy; creator never calls setRankedRewards.

## Attack walkthrough

1. Create + join without setting ranked rewards.
2. Start → end → conclude with a winner.
3. setRankedRewards now reverts (not Created).
4. claimRewards reverts RankedRewardsNotSet.

## Diagrams

```mermaid
sequenceDiagram
    participant C as Creator
    participant SM as SessionManager
    participant R as FixedRanksReward
    participant W as Winner
    C->>SM: createGame no setRankedRewards
    C->>SM: startAndRevealGameQuestion
    Note over SM: Ongoing without rewards config
    C->>SM: endGame concludeGame
    W->>SM: claimRewards
    SM->>R: getReward
    R-->>W: revert RankedRewardsNotSet
```

## Impact

All entry fees / prize funds permanently unclaimable once Concluded.

## Fix

**Refuse to start a game until its reward strategy is configured.** `FixedRanksReward` gets a
`rewardsConfigured()` view, and `startAndRevealGameQuestion` requires it before moving the game to
`Ongoing`. Storage layout and the existing functions' signatures are unchanged; the only additions
are that view and a `RewardsNotConfigured` error. This is the fix Majority Games shipped
([a2e353e](https://github.com/Engage-Protocol/engage-protocol/commit/a2e353e664f7707d49a3ca9ca2bea792d731711c),
[96d5fbe](https://github.com/Engage-Protocol/engage-protocol/commit/96d5fbe3132bbbecb509c8ca90cc785587da5e61)).

```diff
         sessionManager = SessionManager(_sm);
     }
 
+    /// FIX: lets SessionManager check that this game's ranks were set before it starts.
+    function rewardsConfigured(uint256 sessionId) external view returns (bool) {
+        return rankedRewards[sessionId].length > 0;
+    }
+
     /// @dev Can only set while Created — once Ongoing/Concluded, impossible.
     function setRankedRewards(uint256 sessionId, uint256[] calldata _rankedRewards) external {
```

```diff
     uint256 public minimumContestants = 1;
 
     error RankedRewardsNotSet(uint256 sessionId); // surfaced via reward strategy
+    error RewardsNotConfigured(uint256 gameId);
```

```diff
-    /// @dev Starts game WITHOUT requiring ranked rewards to be configured.
+    /// @dev Starts the game only once its reward strategy is configured.
     function startAndRevealGameQuestion(uint256 _gameId) external {
         Game storage game = games[_gameId];
         require(game.state == SessionState.Created, "created");
         require(game.numContestants >= minimumContestants, "players");
-        // FIX: require(IRewardStrategy(game.rewardStrategy).rewardsConfigured(_gameId), "rewards not set");
-        game.state = SessionState.Ongoing; // @> VULN: starts without checking ranked rewards / numberOfWinners configured
+        require(FixedRanksReward(game.rewardStrategy).rewardsConfigured(_gameId), RewardsNotConfigured(_gameId)); // FIX
+        game.state = SessionState.Ongoing;
     }
```

**Why it stops the exploit.** The pool gets locked because the game leaves `Created`, the only
state in which `setRankedRewards` works, while its ranks are still empty. With the fix the start
of game 1 reverts with `RewardsNotConfigured(1)`, so the game stays in `Created`: the creator can
still set the ranks, and only then can the game start, conclude and pay its winner. In the PoC the
whole `run()` reverts at the start call; replayed step by step, the 10 USDC entry fee waits in a
`Created` game and, once ranks are set, the winner claims all 10 USDC and nothing stays in the
`SessionManager`.

**Provenance.** Cyfrin recommended a `rewardsConfigured()` function on the reward strategies,
checked by `startAndRevealGameQuestion`; Majority Games implemented exactly that (a2e353e adds the
view to `IRewardStrategy`, `FixedRanksReward` and `ProportionalToXPReward`, where it checks
`numberOfWinners > 0`; 96d5fbe adds the `require` to the start). The reduced PoC has no
`IRewardStrategy` interface and no `ProportionalToXPReward`, so the check is called through the
`FixedRanksReward` type the file already uses in `claimRewards`. The rest of a2e353e (bounds on
`setNumberOfWinners`) is a separate hardening and is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of.sol](patch/src/test/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of.sol);
[test/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of_patch.sol](test/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: game concludes, the claim reverts, 10 USDC stays locked in `SessionManager`, winner gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `RewardsNotConfigured(1)`; replayed step by step the game stays `Created`, ranks can still be set, and the winner then claims all 10 USDC |
| `test_patched_configuredGamePaysWinner` (functionality) | PASS: ranks set while `Created`, two players pay in, the game starts and the winner is paid the 20 USDC pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new `require` in
`startAndRevealGameQuestion`, where the start reverts.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65377-impossible-to-claim-rewards-when-ranked-rewards-or-number-of.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md
- Reduced source provenance: Engage-Protocol/engage-protocol @ cca0cb3; fixed in a2e353e / 96d5fbe
