# Majority Protocol — start without XPTiers yields zero unclaimable rewards

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · sector/gaming · severity/high · genome: frozen-funds · permanent · timestamp-dependence

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — without XP tiers, proportional rewards are zero and claim reverts; prize pool locked |
| **Protocol** | Majority Protocol |
| **Bug class** | startAndRevealGameQuestion does not require XP tiers |
| **Finding** | Cyfrin (Dacian) · #65378 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`setXPTiers` is only allowed in `Created`, but the game can start without tiers. XP computation yields 0; `ProportionalToXPReward` then produces zero rewards and `_distributeRewards` reverts `NoRewardAvailable` — funds locked after Concluded.

**HARM:** 10 USDC prize pool locked; winner receives nothing.

---

## Root cause

No XP-tiers configured check on game start.

## Preconditions

ProportionalToXPReward path; creator sets numberOfWinners but not XP tiers.

## Attack walkthrough

1. Create game, set numberOfWinners, skip setXPTiers.
2. Start (allowed), record results with zero XP, conclude.
3. setXPTiers now fails; claimRewards reverts NoRewardAvailable.

## Diagrams

```mermaid
sequenceDiagram
    participant C as Creator
    participant SM as SessionManager
    participant DS as DefaultSession
    participant W as Winner
    C->>SM: createGame no setXPTiers
    C->>SM: startAndRevealGameQuestion
    Note over DS: XP tiers empty
    C->>DS: recordResults XP equals 0
    W->>SM: claimRewards
    SM-->>W: revert NoRewardAvailable
```

## Impact

Prize funds permanently unclaimable for ProportionalToXP games started without tiers.

## Fix

**Refuse to start a game whose XP tiers are not set.** `startAndRevealGameQuestion()` now asks
the game's session strategy for `getXPTiers(gameId)` and reverts with a new
`XpTiersNotSet(gameId)` error while the array is empty. Nothing else changes: no storage, no
function signatures, and `setXPTiers` keeps its Created-only rule. This is the fix Majority
Games shipped ([engage-protocol commit 65727de](https://github.com/Engage-Protocol/engage-protocol/commit/65727de8b15027a8ac8b61b7203be692e60f34cb)).

```diff
     error NoRewardAvailable(uint256 gameId);
+    error XpTiersNotSet(uint256 gameId);
 
     function startAndRevealGameQuestion(uint256 _gameId) external {
         Game storage game = games[_gameId];
         require(game.state == SessionState.Created, "created");
-        // FIX: require(xpTiers configured on session strategy);
-        game.state = SessionState.Ongoing; // @> VULN: starts without XP tiers set
+        require(DefaultSession(game.sessionStrategy).getXPTiers(_gameId).length != 0, XpTiersNotSet(_gameId)); // FIX
+        game.state = SessionState.Ongoing;
     }
```

**Why it stops the exploit.** The lock needs the game to leave Created with no tiers: after that
`setXPTiers` is closed for good, every winner is scored 0 XP, `getReward` returns 0 and the claim
reverts `NoRewardAvailable`. With the fix the start itself reverts with `XpTiersNotSet(1)`, so the
game stays in Created, where the creator can still set the tiers. In the PoC the whole `run()`
reverts at that call; no game ever reaches Concluded with the 10 USDC pool stuck in it.

**Provenance.** Cyfrin's recommendation was not to let the game start until the XP tiers are set;
Majority Games implemented that check in commit 65727de and Cyfrin verified it. The same commit
also makes `setXPTiers` one-shot (`XpTiersAlreadySet`) and renames its event; those parts answer a
different issue and are not part of this patch. The real code calls `ISessionStrategy(...)`; the
reduced `SessionManager` uses the file's `DefaultSession` type, as its other strategy calls do.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti.sol](patch/src/test/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti.sol);
[test/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti_patch.sol](test/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: game concludes with the winner at 0 XP, claim fails, 10 USDC stays locked in `SessionManager` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `XpTiersNotSet(1)`; no game created, nothing held by `SessionManager` |
| `test_patched_tiersStillSettableAndWinnerClaims` (functionality) | PASS: start without tiers is refused and the game stays Created; the creator sets tiers, the game runs, the winner gets 100 XP and claims the full 10 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the tiers check in
`startAndRevealGameQuestion()` that now reverts.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65378-impossible-to-claim-rewards-when-xptiers-are-not-set-resulti.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md
- Reduced source provenance: Engage-Protocol/engage-protocol @ cca0cb3; fixed in 65727de
