# Mellow Flexible Vaults — RedeemQueue batch vs claim timestamp mismatch

> **Vulnerability classes:** vuln/dos/frozen-funds · impact/loss-of-funds/direct-drain · locked-funds

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a_exp.sol](test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a.md -->
<!-- date: 2025-07 -->

**AuditVault taxonomy:** `severity/high` · `sector/oracle` · `sector/token` · `platform/sherlock` · `frozen-funds` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — ineligible claimer drains batch; honest redeemer locked out |
| **Protocol** | Mellow Flexible Vaults RedeemQueue |
| **Vulnerable code** | `_handleReport`: `latestEligibleIndex--` after `upperLookupRecent` |
| **Bug class** | Off-by-one timestamp boundary mismatch |
| **Finding** | Sherlock 2025-07-mellow-flexible-vaults · #62107 · **H-2** |
| **Report** | [sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a.md) |
| **Status** | Fixed by protocol (PR #11). Reproduced as standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Batch creation excludes the last request at/before the report timestamp (`index--`).
2. Claim eligibility still allows any request with `ts ≤ priceTimestamp`.
3. User2 claims from a batch funded only by User1; User1 cannot claim.

---

## The vulnerable code

```solidity
latestEligibleIndex = uint256(timestamps.upperLookupRecent(timestamp));
if (latestEligibleIndex == 0) return;
latestEligibleIndex--; // @> VULN
// FIX: remove the decrement
```

---

## Root cause

`upperLookupRecent` already returns the last checkpoint ≤ timestamp. Decrementing excludes that request from the batch while `claim` still treats it as eligible via the price timestamp.

## Attack walkthrough

1. Redeems at T, T+100, T+200 (10M shares each).
2. `handleReport(T+150)` batches only T (User1).
3. User2 (T+100) claims and drains the batch assets.
4. User1 claim reverts — funds locked / stolen.

## Diagrams

```mermaid
sequenceDiagram
    participant U1 as User1
    participant U2 as User2
    participant Q as RedeemQueue
    U1->>Q: redeem at T
    U2->>Q: redeem at T+100
    Q->>Q: handleReport T+150
    Note over Q: batch only U1 after index--
    U2->>Q: claim T+100
    Q-->>U2: full batch assets
    U1->>Q: claim T
    Note over U1: reverts empty batch
```

## Impact

Broken batch accounting permanently strands later-batched shares and lets ineligible claimers take funded assets.

## Sources

- [AuditVault finding #62107](https://github.com/Auditware/AuditVault/blob/main/findings/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a.md)
- [Sherlock issue #65](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging/issues/65)
- Reduced source: `RedeemQueue.sol` @ `sherlock-audit/2025-07-mellow-flexible-vaults@eca8836`

## Fix

**Keep the last eligible redeem in the batch.** `handleReport` no longer decrements
`latestEligibleIndex` after `_upperLookupRecent`. The last request at or before the report
timestamp stays in the batch. Storage layout and the external interface are unchanged.

This is the fix Mellow shipped ([flexible-vaults PR #11](https://github.com/mellow-finance/flexible-vaults/pull/11)):
`RedeemQueue._handleReport` drops `latestEligibleIndex--`.

```diff
                 return;
             }
-            latestEligibleIndex--; // @> VULN: excludes the last eligible request from the batch
-            // FIX: remove the line above
+            // FIX: keep the lookup result so the last eligible request stays in the batch
         }
```

**Why it stops the exploit.** The T+150 report looks up User2 as the last eligible request.
With the decrement gone, batch 0 holds User1 and User2 (20M shares) and `handleReport` tries
to pull 20M assets. The exploit minted only 10M, so `transferFrom` underflows and `run()`
reverts. User2 never claims, User1 is not locked out, and the queue keeps 0 assets.

**Provenance.** Sherlock H-2 recommended removing `latestEligibleIndex--`. Mellow shipped that
deletion in [PR #11](https://github.com/mellow-finance/flexible-vaults/pull/11) (merge
`8ff3ad4`). A later protocol commit also changed the `latestEligibleIndex == 0` early return;
that path is not this finding and is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a.sol](patch/src/test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a.sol);
[test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a_patch.sol](test/62107-h-2-redeemqueue-accounting-mismatch-between-batch-creation-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: batch 0 holds 10M shares, User2 receives 10M assets, User1 receives 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts on arithmetic underflow while funding the 20M batch; User2 holds 0, queue holds 0 |
| `test_patched_eligibleRedeemersClaimFromSharedBatch` (functionality) | PASS: T+150 batches 20M shares; User1 and User2 each claim 10M; User3 waits, then is batched on the T+200 report |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed queue. "Go to the fix" stops on the batch loop that now includes
the last eligible request.
