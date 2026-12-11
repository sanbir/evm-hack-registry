# Recall — [H-07] Incorrect loop indexing in compact()

> **Vulnerability classes:** severity/high · platform/code4rena · sector/staking · sector/governance
>
> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork, no RPC.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/poc` · `severity/high` · protocol Recall

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — while (i < length) never enters when startIdx > pending length — claimable collateral locked |
| **Protocol** | [Recall](https://code4rena.com/reports/2025-02-recall) (IPC / subnet actor) |
| **Finding** | Code4rena 2025-02-recall · #65094 |
| **Report** | [2025-02-recall](https://code4rena.com/reports/2025-02-recall) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

while (i < length) never enters when startIdx > pending length — claimable collateral locked

---

## The vulnerable code

```solidity
while (i < length) { // @> VULN: absolute index vs pending count
```

**Fix:** Use while (i < self.startIdx + self.length) or iterate by pending count.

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
    C -- "yes" --> D["HARM: while (i < length) never enters when startIdx > pending length — claimable collateral locked"]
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

Use while (i < self.startIdx + self.length) or iterate by pending count.

---

## Fix

**Loop compact() up to the queue's tail index, not up to the pending count.** `compact()` now
computes `tail = startIdx + length`, the absolute index one past the last pending release, and
loops `while (i < tail)`. Nothing else changes: the struct, its `uint16` fields, the storage
layout and the return values stay the same.

```diff
         uint16 i = self.startIdx;
-
+        uint16 tail = i + length; // FIX: absolute index one past the last pending release
         uint16 newLength = length;
         uint256 amount;
-        while (i < length) { // @> VULN: compares absolute index i (startIdx) with pending count length — when startIdx >= length loop never runs
+        while (i < tail) { // FIX: loop over absolute indices startIdx..tail-1, not 0..length-1
             // FIX: while (i < self.startIdx + self.length)  OR while (processed < length && ...)
             StakingRelease memory release = self.releases[i];
```

**Why it stops the exploit.** The pending releases live at absolute indices
`startIdx..startIdx+length-1`, but the old loop compared the absolute index with the pending
count. With `startIdx = 100` and `length = 15` the first check, `100 < 15`, failed and the 15 ETH
of matured releases stayed locked. With the fix the check is `100 < 115`: the loop walks indices
100..114, `claim()` pays the validator 15 ETH, `startIdx` moves to 115 and the pending length to 0.
The run's own check that nothing was paid (`require(paid == 0)`) then reverts with
`must pay nothing due to bug`.

**Provenance.** Recall confirmed the finding. The code comes from IPC, which Recall's subnet
contracts fork, and IPC fixed it in
[consensus-shipyard/ipc#1333](https://github.com/consensus-shipyard/ipc/pull/1333) (commit
`27cfb77`, "fix: fix release queue compact"): `length`/`startIdx` became `head`/`tail` pointers
and the loop became `for (; head < tail;)`. The patch takes the part of that fix that removes this
bug, the loop bound at the tail index, and computes the tail from the existing fields
(`startIdx + length`, the value IPC stores as `tail`). IPC's widening of the fields to `uint32`
and their rename are left out: they change the storage layout and are not needed for this bug. The
audit's recommendation, `while (i < self.startIdx + self.length)`, gives the same bound.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom.sol](patch/src/test/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom.sol);
[test/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom_patch.sol](test/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `claim()` pays 0, the 15 releases of 1 ETH stay at indices 100..114, `startIdx` stuck at 100 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `must pay nothing due to bug`; the same state then pays 15 ETH, `startIdx` 115, nothing pending |
| `test_patched_claimAcrossCompactions` (functionality) | PASS: 115 pushed releases; claims pay 100, then 0 while locked, then 15 with `startIdx` 100 > length 16, then the 1 ETH pushed late; 116 ETH paid exactly once, then `NoCollateralToWithdraw` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed queue. "Go to the fix" stops on the loop condition that now enters.

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65094-h-07-incorrect-loop-indexing-in-libaddressstakingreleasescom.md)
- [Code4rena report 2025-02-recall](https://code4rena.com/reports/2025-02-recall)
- Reduced source: [code-423n4/2025-02-recall@ab5f90b9](https://github.com/code-423n4/2025-02-recall/tree/ab5f90b9b0322016ecce6dd71c528a935544bec5)
