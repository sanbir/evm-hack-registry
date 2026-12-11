# Majority Protocol — refundCancelledGame missing join check

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · sector/gaming · severity/high · genome: missing · direct-drain · timestamp-dependence

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any cancelled game can be drained of entry fees by a permissionless attacker who never joined |
| **Protocol** | Majority Protocol (Engage / Majestic Games) |
| **Bug class** | Missing join check on refundCancelledGame |
| **Finding** | Cyfrin (Dacian) · #65373 · 2026-01-27 majority-protocol-v2.0 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`SessionManager.refundCancelledGame` only checks that the game is `Cancelled`, then refunds `ticketPrice` to `msg.sender` without verifying `contestants[gameId][msg.sender]`. An attacker who never joined can drain the entire cancelled-game pool; legitimate players then cannot refund.

**HARM:** attacker receives all deposited entry fees (10 USDC in the PoC); victim refund reverts `NotEnoughFunds`.

---

## Root cause

`_refundEntryFee` pays whoever calls; `refundCancelledGame` never gates on join status.

## Preconditions

A game has at least one paying contestant and is cancelled by the creator.

## Attack walkthrough

1. Victim joins and pays the entry fee.
2. Creator cancels the game.
3. Attacker (never joined) calls `refundCancelledGame` and receives `ticketPrice`.
4. Victim's refund reverts because the pool is empty.

## Diagrams

```mermaid
sequenceDiagram
    participant V as Victim
    participant SM as SessionManager
    participant A as Attacker
    V->>SM: joinGame pays ticketPrice
    Note over SM: cancelGame
    A->>SM: refundCancelledGame
    Note over SM: no contestants check
    SM-->>A: ticketPrice drained
    V->>SM: refundCancelledGame
    SM-->>V: revert NotEnoughFunds
```

## Impact

Permissionless drain of every cancelled game's entry-fee balance.

## Fix

**Only let players who joined the game claim a cancelled-game refund.** `refundCancelledGame`
now requires `contestants[_gameId][msg.sender]` before it calls `_refundEntryFee`; nothing else
changes (no storage, interface or other function is touched). This is the fix Majority Games
shipped ([engage-protocol commit 7692203](https://github.com/Engage-Protocol/engage-protocol/commit/7692203e579204d829bbb558716a5c8637ac2ef5)),
applied verbatim to the PoC's reduced `SessionManager`.

```diff
     /// @notice Refunds the entry fee to a participant for a cancelled session.
-    /// @dev VULN: does not require contestants[_gameId][msg.sender].
+    /// @dev FIX: requires contestants[_gameId][msg.sender] (the caller must have joined).
     function refundCancelledGame(uint256 _gameId) external {
         require(games[_gameId].state == SessionState.Cancelled, "not cancelled");
-        // FIX: require(contestants[_gameId][msg.sender], NotJoined(msg.sender, _gameId));
-        _refundEntryFee(_gameId, msg.sender); // @> VULN: no join check — any address drains ticketPrice
+        require(contestants[_gameId][msg.sender], NotJoined(msg.sender, _gameId)); // FIX: only contestants get a refund
+        _refundEntryFee(_gameId, msg.sender);
         emit RefundRequested(_gameId, msg.sender);
     }
```

**Why it stops the exploit.** The attack is a single call: the `Attacker` contract, which never
called `joinGame`, asks for a refund of the cancelled game. The `Cancelled` state check still
passes, but `contestants[1][attacker]` is false, so the call reverts with
`NotJoined(attacker, 1)` before any token moves. The attacker ends with 0 USDC instead of 10; the
pool keeps the victim's 10 USDC and the victim's own refund then succeeds.

**Provenance.** Cyfrin's recommendation was to only allow users who joined a game to claim
refunds; Majority Games implemented it as the one-line `require` above (commit 7692203,
"Cyfrin/audit-2025-07-majority-games-engage/issues/35"), and Cyfrin verified the fix. The patch
replaces the PoC's commented-out `FIX` line with that `require`, so line numbers are unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess.sol](patch/src/test/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess.sol);
[test/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess_patch.sol](test/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker receives the 10 USDC entry fee, SessionManager left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotJoined`; replayed step by step, the attacker gets 0, the pool keeps 10 USDC and the victim is refunded 10 USDC |
| `test_patched_joinedPlayersRefundedOnce` (functionality) | PASS: two joined players are each refunded 10 USDC after cancellation; a second refund reverts `AlreadyRefunded`; refunds before cancellation revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `SessionManager`. "Go to the fix" stops on the new `require` in
`refundCancelledGame`, where the attacker's refund reverts with `NotJoined`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md
- Reduced source provenance: Engage-Protocol/engage-protocol @ cca0cb3; fixed in 7692203
