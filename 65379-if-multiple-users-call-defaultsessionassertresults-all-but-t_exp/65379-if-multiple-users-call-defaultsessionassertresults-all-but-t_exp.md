# Majority Protocol — multi assertResults causes bond loss for all but first

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · sector/gaming · severity/high · genome: missing-modifier · direct-drain · dos-resistance

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — second (and later) assertResults callers permanently lose their UMA USDC bonds |
| **Protocol** | Majority Protocol |
| **Bug class** | No per-session uniqueness on assertDataFor; recordResults reverts on second resolve |
| **Finding** | Cyfrin (Dacian) · #65379 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`assertResults` is permissionless and accepts multiple bonds for the same `sessionId`. The first successful `recordResults` fills `winners[sessionId]`; the second reverts `WinnersAlreadyRecorded` inside the OO callback, so later asserters never recover their bonds (UMA docs: callbacks must not revert).

**HARM:** second asserter loses 250 USDC bond permanently.

---

## Root cause

No session-level assertion uniqueness; callback path reverts instead of no-op when winners already recorded.

## Preconditions

Game in Ended state; two users independently call assertResults with bonds.

## Attack walkthrough

1. User A asserts results (posts bond).
2. User B asserts same session (posts bond).
3. OO resolves A truthfully — winners set, A recovers bond.
4. OO resolves B — recordResults reverts; B's bond stuck.

## Diagrams

```mermaid
sequenceDiagram
    participant A as UserA
    participant B as UserB
    participant DS as DefaultSession
    participant OO as OptimisticOracle
    A->>DS: assertResults bond
    B->>DS: assertResults bond
    OO->>DS: assertionResolvedCallback A
    Note over DS: winners recorded A bond returned
    OO->>DS: assertionResolvedCallback B
    Note over DS: WinnersAlreadyRecorded reverts
    Note over OO: B bond stuck
```

## Impact

All but the first successful asserter lose their minimum USDC bonds.

## Fix

**Return from the oracle callback instead of reverting once a session's results are recorded.**
`assertionResolvedCallback` now returns early when the assertion was already processed or the
session's `winners` are already set, so it never reaches the `WinnersAlreadyRecorded` revert in
`recordResults`. The change replaces the fix comment on line 207 with one line; storage layout,
`assertResults`, `recordResults` and the external interface are unchanged.

```diff
     function assertionResolvedCallback(bytes32 assertionId, bool assertedTruthfully) public {
         require(msg.sender == address(optimisticOracle), NotOptimisticOracle(msg.sender));
-        // FIX (4c5483f): if (assertions[assertionId].resolved) { return; }
+        if (assertions[assertionId].resolved || winners[assertions[assertionId].sessionId].length != 0) return; // FIX: no revert
         if (assertedTruthfully) {
             assertions[assertionId].resolved = true;
             recordResults(assertions[assertionId].sessionId, assertionId);
```

**Why it stops the exploit.** The bond is lost because the oracle only pays an asserter back
when the resolution callback succeeds, and B's callback reverted inside `recordResults`. With the
fix, A's assertion still records the winners and A gets its 250 USDC back; when B's assertion
resolves, `winners[1]` is already set, so the callback returns, the oracle completes the
settlement and returns B's 250 USDC too. No bond is left on the oracle, and B's assertion cannot
overwrite the recorded winners. The PoC's `run()` requires B's callback to fail, so on the
patched code it reverts with `second settle callback must fail`.

**Provenance.** Cyfrin recommends either preventing multiple in-process assertions per session or
returning in the callback without reverting if it was already processed. Majority's fix commit
[4c5483f](https://github.com/Engage-Protocol/engage-protocol/commit/4c5483fd6f39b49f2fcd93055151244b4b6cd262)
returns early (emitting `AssertionAlreadyResolved`) only when the same `assertionId` is already
resolved. A second user's assertion has its own id with `resolved == false`, so in that code it
still reaches `recordResults` and reverts with `WinnersAlreadyRecorded`; the repository's current
`DefaultSession` keeps the same check, and its later `sessionHasAssertion` flag is written but not
checked in `assertDataFor`. The patch keeps the shipped per-assertion check and adds the
session-level condition the recommendation asks for, so the scenario in this finding is covered.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t.sol](patch/src/test/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t.sol);
[test/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t_patch.sol](test/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: A recovers 250 USDC, B ends with 0, 250 USDC stuck on the oracle |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `second settle callback must fail`; replaying the same calls, both callbacks succeed, A and B each get 250 USDC back, the oracle holds 0 and the winners stay as recorded |
| `test_patched_firstTrueAssertionRecordsWinners` (functionality) | PASS: a false assertion is deleted, the first true assertion records the winners, a later assertion with other winners settles without overwriting them, a repeated callback is a no-op |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on B's callback, which now returns
instead of reverting.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md
- Reduced source provenance: Engage-Protocol/engage-protocol @ cca0cb3; fixed in 4c5483f
