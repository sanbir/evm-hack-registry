# Majority Protocol — re-join after leave permanently locks second entry fee

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · sector/gaming · severity/high · genome: frozen-funds · locked-funds · dos-resistance

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — second entry fee permanently locked after leave/rejoin then cancel |
| **Protocol** | Majority Protocol |
| **Bug class** | hasRefunded not cleared on re-join / rejoin allowed after refund |
| **Finding** | Cyfrin (Dacian) · #65375 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

After `leaveRescheduledGame` sets `hasRefunded[gameId][player]=true`, `_payEntryFee` on re-join never clears that flag. When the game is later cancelled, `refundCancelledGame` reverts `AlreadyRefunded` and the second fee stays in SessionManager forever.

**HARM:** 10 USDC stuck in SessionManager; player cannot recover the re-join fee.

---

## Root cause

`hasRefunded` is sticky across re-joins; `_payEntryFee` does not reset it.

## Preconditions

Game is rescheduled so leave is allowed; player leaves (refunded), re-joins, then game is cancelled.

## Attack walkthrough

1. Join, reschedule, leave (refund + hasRefunded=true).
2. Re-join (pays again; flag still true).
3. Cancel; refund reverts AlreadyRefunded.
4. Second fee locked.

## Diagrams

```mermaid
sequenceDiagram
    participant U as User
    participant SM as SessionManager
    U->>SM: joinGame
    Note over SM: rescheduleGame
    U->>SM: leaveRescheduledGame
    Note over SM: hasRefunded true
    U->>SM: joinGame again
    Note over SM: fee paid flag still true
    Note over SM: cancelGame
    U->>SM: refundCancelledGame
    SM-->>U: revert AlreadyRefunded
```

## Impact

User funds permanently locked in the immutable SessionManager.

## Fix

**Refuse to let a refunded player re-join the same game.** `joinGame()` now reverts with
`AlreadyRefunded` when `hasRefunded[gameId][player]` is already set, before any fee is taken.
Nothing else changes: same storage layout, same external interface. This is the fix Majestic
Games shipped ([engage-protocol commit 3ac5654](https://github.com/Engage-Protocol/engage-protocol/commit/3ac565495df69ba8936be9d3d91a77eeb639b366)).

```diff
             games[_gameId].state == SessionState.Created || games[_gameId].state == SessionState.Ongoing,
             "bad state"
         );
-        // FIX (3ac5654): require(!hasRefunded[_gameId][msg.sender], AlreadyRefunded(msg.sender, _gameId));
+        require(!hasRefunded[_gameId][msg.sender], AlreadyRefunded(msg.sender, _gameId)); // FIX (3ac5654): a refunded player cannot re-join
         _payEntryFee(_gameId, msg.sender);
         contestants[_gameId][msg.sender] = true;
         games[_gameId].numContestants++;
```

**Why it stops the exploit.** The fee gets locked only because a player whose `hasRefunded` flag
is already true can pay a second entry fee. With the fix the re-join after
`leaveRescheduledGame` reverts with `AlreadyRefunded` before `_payEntryFee` runs, so the second
10 USDC never reaches `SessionManager`, and the later cancel has nothing of the player's to
strand. In the PoC the whole `run()` reverts at the re-join; stepped through by hand, the player
keeps both 10 USDC fees and `SessionManager` holds 0.

**Provenance.** Cyfrin recommended the opposite approach: clear `hasRefunded` in `_payEntryFee`
so a re-joined player can be refunded again. The protocol instead blocked refunded players from
re-joining the same game (commit 3ac5654, verified by Cyfrin). The patch follows the shipped
fix. A side effect of that choice: a player who left a rescheduled game cannot come back to it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched.sol](patch/src/test/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched.sol);
[test/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched_patch.sol](test/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 10 USDC stuck in `SessionManager`, `hasRefunded` still true, refund after cancel fails |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AlreadyRefunded(player, 1)`; `SessionManager` holds 0 |
| `test_patched_rejoinRejectedNoFeeLocked` (same steps, one by one) | PASS: refund on leave, re-join reverts, player keeps 20 USDC, 0 locked after cancel |
| `test_patched_cancelledGameRefundsContestant` (functionality) | PASS: a contestant of a cancelled game gets the 10 USDC back once |
| `test_patched_joinAndLeaveRescheduledGame` (functionality) | PASS: join, reschedule and leave still refund the fee |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `SessionManager`. "Go to the fix" stops on the `hasRefunded` check
in `joinGame()` that rejects the re-join.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md
- Reduced source provenance: Engage-Protocol/engage-protocol @ cca0cb3; fixed in 3ac5654
