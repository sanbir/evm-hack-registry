# Gondi — incorrect `_pendingWithdrawal` accounting in queueClaiming

> **Vulnerability classes:** vuln/precision-loss · vuln/locked-funds · vuln/accounting

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.sol](test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — assignment (`=`) instead of `+=` erases earlier queues' contributions to a newer queue's pending withdrawal; funds zeroed in `getTotalReceived` cannot be recovered |
| **Protocol** | [Gondi](https://www.gondi.xyz) — ERC4626 lending pool withdrawal queues |
| **Vulnerable code** | `Pool._updatePendingWithdrawalWithQueue`: `_pendingWithdrawal[secondIdx] = pendingForQueue` |
| **Bug class** | Missing accumulation in multi-queue distribution |
| **Finding** | Code4rena — Gondi, 2024-04 · #35211 · reporter **bin2chen** |
| **Report** | [code4rena.com/reports/2024-04-gondi](https://code4rena.com/reports/2024-04-gondi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.md) |
| **Status** | Audit finding — confirmed; mitigated (missing `+`) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `queueClaimAll` walks each queue's `getTotalReceived` and distributes into newer queues.
2. Distribution writes `_pendingWithdrawal[secondIdx] = pendingForQueue`.
3. A second older queue overwrites the same index instead of accumulating.
4. Earlier claimable amounts are lost after `getTotalReceived` is cleared.

## The vulnerable code

```solidity
// Pool._updatePendingWithdrawalWithQueue
uint256 pendingForQueue = totalReceived.mulDivDown(queueAccounting.thisQueueFraction, PRINCIPAL_PRECISION);
totalReceived -= pendingForQueue;

// @> VULN: assignment erases prior distributions into secondIdx
_pendingWithdrawal[secondIdx] = pendingForQueue;
// FIX: _pendingWithdrawal[secondIdx] += pendingForQueue;
```

## Root cause

Multi-source distribution into a shared pending array must accumulate. Using `=` keeps only the last source's contribution; prior sources are already zeroed in `getTotalReceived`, so the lost amount is permanent.

## Attack walkthrough

1. Queue 0 and queue 1 each have `getTotalReceived = 100e18`.
2. Queue 2 has a 50% `thisQueueFraction` (claimant).
3. Processing queue 0 sets `pending[2] = 50e18`.
4. Processing queue 1 sets `pending[2] = 50e18` again (overwrite).
5. Expected with `+=`: `100e18`. Actual: `50e18`. **50e18 lost.**

## Diagrams

```mermaid
flowchart TD
  A["getTotalReceived 0 = 100"] --> B["distribute to queue 2"]
  B --> C["pending 2 = 50"]
  D["getTotalReceived 1 = 100"] --> E["distribute to queue 2"]
  E --> F["pending 2 = 50 OVERWRITE"]
  C --> F
  F --> G["lost 50 forever"]
```

## Impact

Withdrawal-queue depositors under-receive their pro-rata liquidation proceeds; erased amounts are unrecoverable after `getTotalReceived` is zeroed. Confirmed high; fixed by changing `=` to `+=`.

## Fix

**Accumulate each older queue's share into `_pendingWithdrawal`.** In
`_updatePendingWithdrawalWithQueue` the write to `_pendingWithdrawal[secondIdx]` becomes `+=`.
That one operator (and its comment) is the whole change: storage layout, interface and the
distribution maths are as before. This is the fix Gondi shipped (the mitigation table lists it
as "Missing `+`", PR #374 in their contracts repo), confirmed in the
[C4 mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/49).

```diff
             // @audit this should be _pendingWithdrawal[secondIdx] += pendingForQueue;
             // FIX: _pendingWithdrawal[secondIdx] += pendingForQueue;
-            // @> VULN: assignment overwrites prior queues' contributions (need +=)
-            _pendingWithdrawal[secondIdx] = pendingForQueue;
+            // FIX: accumulate, so every older queue's share is kept (Gondi PR #374)
+            _pendingWithdrawal[secondIdx] += pendingForQueue;
             unchecked {
                 ++i;
             }
```

**Why it stops the exploit.** `queueClaimAll` processes queue 0 and then queue 1, and each sends
50e18 (50% of its 100e18 received) to queue 2. The vulnerable `=` kept only queue 1's 50e18 after
`getTotalReceived[0]` had already been zeroed. With `+=`, queue 2's pending withdrawal is
50e18 + 50e18 = 100e18. The run's check that only the last write survived
(`require(actualQ2 == 50e18)`) reverts with `only last write kept`, the run is rolled back and
no loss is recorded. Claiming the same state on the patched pool gives `pendingAt(2) == 100e18`.

**Provenance.** Gondi's mitigation for C4 2024-04 H-09
([mitigation README](https://github.com/code-423n4/2024-05-gondi-mitigation#mitigation-of-high--medium-severity-issues),
fix PR pixeldaogg/florida-contracts#374): `_pendingWithdrawal[secondIdx] += pendingForQueue;`,
the same change the finding recommended. The wardens' mitigation reviews
([oakcobalt](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/49),
[minhquanym](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/58),
[bin2chen](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/10)) quote
that line and confirm it. The patch applies it at the same line of this PoC's reduced `Pool`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.sol](patch/src/test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.sol);
[test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai_patch.sol](test/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_queueClaim_overwrites_prior_pendingWithdrawal` (control, original code) | PASS: queue 2 gets 50e18 of the expected 100e18, 50e18 lost |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `only last write kept`; no loss recorded; claiming the same state gives `pendingAt(2) == 100e18` |
| `test_patched_queueClaimAccumulatesEverySource` (functionality) | PASS: one source (100e18) gives queue 1 40e18 and queue 2 30e18; two sources (100e18 and 60e18) give 64e18 and 48e18; a second claim distributes nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the `+=` as queue 1's 50e18 is added to
the 50e18 queue 0 already credited.

## Taxonomy

- genome: precision-loss, locked-funds, liquidation-underwater, oracle-freshness
- sector: lending, staking-pool
- severity: high
- platform: code4rena

## Sources

- [AuditVault finding #35211](https://github.com/Auditware/AuditVault/blob/main/findings/35211-h-09-incorrect-accounting-of-pendingwithdrawal-in-queueclai.md)
- [Code4rena report 2024-04-gondi](https://code4rena.com/reports/2024-04-gondi)
- Reduced from [code-423n4/2024-04-gondi@b9863d7](https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/pools/Pool.sol#L643-L684) `_updatePendingWithdrawalWithQueue`
