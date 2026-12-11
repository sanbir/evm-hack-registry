# Recall — [H-04] Overflow count of messages in bottom-up batch

> **Vulnerability classes:** severity/high · platform/code4rena · sector/staking · sector/governance
>
> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork, no RPC.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/poc` · `severity/high` · protocol Recall

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Overpopulated cut batch permanently fails ensureValidCheckpoint — bottom-up halt |
| **Protocol** | [Recall](https://code4rena.com/reports/2025-02-recall) (IPC / subnet actor) |
| **Finding** | Code4rena 2025-02-recall · #65091 |
| **Report** | [2025-02-recall](https://code4rena.com/reports/2025-02-recall) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Overpopulated cut batch permanently fails ensureValidCheckpoint — bottom-up halt

---

## The vulnerable code

```solidity
b.msgs.push(batch.msgs[i]); // @> VULN: push without max-size check
```

**Fix:** Enforce maxMsgsPerBottomUpBatch on every push into a cut batch.

---

## Root cause

See vulnerable line above. Reduced synthetic preserves the blamed statement verbatim (`@> VULN`).

---

## Preconditions

- Audited Recall / IPC contracts at contest commit `ab5f90b9`.
- Attack path as described in the Code4rena report.

---

## Attack walkthrough

1. Deploy the synthetic vulnerable surface.
2. Execute the attack in `Exploit.run()`.
3. Assert the report's concrete harm (funds / liveness / forged consensus).

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker crafts inputs"] --> B["Vulnerable function executes"]
    B --> C{"Bug condition?"}
    C -- "yes" --> D["HARM: Overpopulated cut batch permanently fails ensureValidCheckpoint — bottom-up halt"]
    C -- "no" --> E["Would be safe if fixed"]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant S as State
    A->>V: trigger
    V->>S: bad update
    Note over V: @> VULN line
    S-->>A: harm realized
```

## Remediation

Enforce maxMsgsPerBottomUpBatch on every push into a cut batch.

---

## Fix

**Refuse to push a cut batch past maxMsgsPerBottomUpBatch.** `storeBottomUpMsgBatch()` now
requires the batch stored at the cut height to hold fewer than `maxMsgsPerBottomUpBatch` messages
before every push, and reverts `MaxMsgsPerBatchExceeded` otherwise. The require takes the place of
the old comment line next to the push, so no other line moves; storage layout and the interface are
unchanged.

```diff
             // We need to push because initializing an array with a static
             // length will cause a copy from memory to storage, making
             // the compiler unhappy.
-            b.msgs.push(batch.msgs[i]); // @> VULN: push without max-size check — cut batches can exceed maxMsgsPerBottomUpBatch
-            // FIX: require(b.msgs.length < maxMsgsPerBottomUpBatch) before push, or refuse over-full cuts
+            require(b.msgs.length < maxMsgsPerBottomUpBatch, "MaxMsgsPerBatchExceeded"); // FIX: a cut batch never exceeds the max
+            b.msgs.push(batch.msgs[i]);
             unchecked {
                 ++i;
             }
```

**Why it stops the exploit.** Cuts are keyed by `block.number`, so two cuts in the same block land
in the same stored batch. On the original code the attack's 11th commit cuts 10 messages into the
`block.number` batch, messages 12 to 20 refill the next-epoch batch, and the 21st commit cuts those
10 into the same batch as well: it ends up with 20 messages, and `ensureValidCheckpoint(20)` reverts
`MaxMsgsPerBatchExceeded` for any checkpoint that carries it. With the fix the first cut still
stores 10 messages, but the second cut's first push sees `10 < 10` fail, so the 21st commit reverts
and `run()` is rolled back. No batch ever holds more than 10 messages; a sender whose commit is
refused can commit again in the next block, where it starts a fresh cut.

**Provenance.** This follows the warden's recommended mitigation (no batch may hold more than
`maxMsgsPerBottomUpBatch` messages) in the
[Code4rena report](https://code4rena.com/reports/2025-02-recall). The report records no sponsor
response or fix link for H-04, and the archived
[recallnet/ipc](https://github.com/recallnet/ipc/blob/main/contracts/contracts/lib/LibGateway.sol)
`main` branch still has the unchecked push. Upstream IPC later removed the in-block cut altogether
([consensus-shipyard/ipc commit c5fd354](https://github.com/consensus-shipyard/ipc/commit/c5fd3549b2),
PR #1363), as part of a checkpoint redesign that executes bottom-up messages in Merkle-committed
batches (PR #1330); that redesign is far larger than this bug, so the patch implements the
recommendation in place instead. One trade-off: once a block already has a full cut and the
next-epoch batch is full again, further commits in that block revert until the next block.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot.sol](patch/src/test/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot.sol);
[test/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot_patch.sol](test/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the cut batch holds 20 messages, `ensureValidCheckpoint(20)` reverts `MaxMsgsPerBatchExceeded` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MaxMsgsPerBatchExceeded`; no cut batch exists and nothing is overpopulated |
| `test_patched_cutBatchStaysWithinMax` (the attack's commits one by one) | PASS: 20 commits go through, the 21st reverts, the cut batch holds exactly 10 and `ensureValidCheckpoint(10)` passes |
| `test_patched_commitsAndCutsStillWork` (functionality) | PASS: a full batch is still cut at the 11th commit, and the refused commit goes through in the next block as a new cut of 10 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the require in
`storeBottomUpMsgBatch` that refuses the second cut's first push.

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot.md)
- [Code4rena report 2025-02-recall](https://code4rena.com/reports/2025-02-recall)
- Reduced source: [code-423n4/2025-02-recall@ab5f90b9](https://github.com/code-423n4/2025-02-recall/tree/ab5f90b9b0322016ecce6dd71c528a935544bec5)
