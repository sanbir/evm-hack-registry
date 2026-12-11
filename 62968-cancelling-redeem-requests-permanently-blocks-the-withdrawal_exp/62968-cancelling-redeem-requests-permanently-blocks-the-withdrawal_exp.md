# Accountable — Cancelling redeem requests permanently blocks the withdrawal queue

> **Vulnerability classes:** vuln/liveness/queue-deadlock · vuln/logic/pointer-not-advanced · frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal_exp.sol](test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/lending` · `sector/staking` · `platform/cyfrin` · `frozen-funds` · `permanent` · `cross-contract-state-consistency`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — withdrawal queue permanently stuck; no subsequent user can withdraw |
| **Protocol** | Accountable (credit vaults) — `AccountableWithdrawalQueue` |
| **Vulnerable code** | `AccountableWithdrawalQueue::_processUpToShares` — `if (shares_ == 0) break;` before advancing `nextRequestId` |
| **Bug class** | Empty-head queue deadlock (pointer not advanced on deleted entry) |
| **Finding** | Cyfrin 2025-10-16 Accountable v2.0 · #62968 · reporter **Immeas** |
| **Report** | [Cyfrin Accountable v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-16-cyfrin-accountable-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal.md) |
| **Status** | Audit finding — fixed by Accountable; verified by Cyfrin. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Redeem requests sit in a FIFO queue keyed by `nextRequestId` (head).
2. Cancelling a request fully deletes the entry (`controller = address(0)`) without advancing the head.
3. Processing reads the empty head, `_processRequest` returns `(0, 0, true)`, and the outer loop does `if (shares_ == 0) break` **before** `++nextRequestId`.
4. Every later process call deadlocks on the same empty head; tail redeemers never become claimable.

---

## The vulnerable code

```solidity
(uint256 shares_, uint256 assets_, bool processed_) =
    _processRequest(request_, liquidity, maxShares_, precision_);

if (shares_ == 0) break; // @> VULN: empty head returns (0,0,true) but break skips ++nextRequestId
// FIX: if (shares_ == 0) { if (processed_) { ++nextRequestId; continue; } break; }
```

---

## Root cause

Deleted head slots are treated as “processed” but the loop still breaks on `shares_ == 0` without advancing the pointer. The cancel path clears storage without moving `nextRequestId`, so a single dust cancel at the head bricks the entire queue.

## Preconditions

- Instant (or any) cancel path that fully deletes a request currently at the head.
- At least one subsequent redeem request enqueued behind the deleted head.

## Attack walkthrough

1. Alice enqueues a tiny redeem → becomes head (`requestId = 1`).
2. Alice cancels; head entry deleted; `nextRequestId` stays `1`.
3. Charlie enqueues a large, fully funded redeem (`requestId = 2`).
4. `processUpToShares` / `processUpToRequestId` hit empty head, break, return 0.
5. Charlie remains fully pending and unclaimable forever.

## Diagrams

```mermaid
flowchart TD
    A["Alice requestRedeem head id=1"] --> B["Alice cancelRedeem deletes head"]
    B --> C["nextRequestId still 1"]
    C --> D["Charlie requestRedeem tail id=2"]
    D --> E["processUpToShares"]
    E --> F{"head.controller == 0"}
    F --> G["shares_ = 0 → break"]
    G --> H["nextRequestId never advances"]
    H --> I["Charlie stuck pending forever"]
```

## Impact

Permanent liveness failure of the withdrawal queue. All subsequent redeemers cannot exit; funds remain locked behind a bricked head pointer.

## Fix

**Advance the queue head past a deleted request instead of stopping on it.** In
`processUpToShares` and `processUpToRequestId`, a request that comes back with `shares_ == 0`
but `processed_ == true` (an entry deleted by a cancel) now moves `nextRequestId` on and the loop
continues; only a request that could not be processed (`processed_ == false`, not enough
liquidity) still stops the loop. The cancel path, the storage layout and the interface are
unchanged. The new branch is written on the original line, so line numbers do not move.

```diff
             (uint256 shares_, uint256 assets_, bool processed_) =
                 _processRequest(request_, liq, remaining);
 
-            if (shares_ == 0) break; // @> VULN: empty/deleted head returns (0,0,true) but break skips ++nextRequestId → permanent deadlock
-            // FIX: if (shares_ == 0) { if (processed_) { ++nextRequestId; continue; } break; }
+            if (shares_ == 0) { if (processed_) { ++nextRequestId; continue; } break; } // FIX: skip a deleted head
+            // (a deleted entry returns processed_ = true: advance past it; a request short of liquidity still stops the loop)
 ...
             (uint256 shares_, uint256 assets_, bool processed_) =
                 _processRequest(request_, liq, type(uint256).max);
 
-            if (shares_ == 0) break; // @> VULN: same head-deadlock on empty slot
+            if (shares_ == 0) { if (processed_) { ++nextRequestId; continue; } break; } // FIX: same skip of a deleted head
```

**Why it stops the exploit.** The deadlock needs processing to stop on Alice's cancelled head
(request 1, `controller == address(0)`), which `_processRequest` reports as `(0, 0, true)`. With
the fix the loop moves `nextRequestId` to 2 and goes on to Charlie: his 500e6 shares are filled
from the 1000e6 of liquidity, become claimable, and the head moves to 3.
`processUpToShares` returns 500e6 instead of 0, so the run's check that processing did nothing
(`require(usedOnProcess == 0)`) reverts with `deadlock: processing must do nothing` and the run is
rolled back. Replaying the same steps outside the exploit leaves Charlie with 500e6 claimable,
0 pending, and 500e6 of liquidity in the queue.

**Provenance.** Cyfrin's recommendation (Accountable v2.0, reported by Immeas): when the request
was processed, increment `nextRequestId` and `continue` instead of `break`. Accountable fixed the
finding in commits `2df3becf` and `b432631` of its `credit-vaults-internal` repository, which is
not public, so the shipped code could not be read; Cyfrin's verification note says the counter is
now incremented if the request was processed even when shares were 0, the same change. The patch
applies it to both processing loops of the PoC's queue.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal.sol](patch/src/test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal.sol);
[test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal_patch.sol](test/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cancelHeadDeadlocksQueue` (control, original code) | PASS: processing uses 0, Charlie 500e6 pending and 0 claimable, `nextRequestId` stuck at 1 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deadlock: processing must do nothing`; replayed, processing uses 500e6, Charlie 500e6 claimable, `nextRequestId` 3 |
| `test_patched_processUpToRequestIdSkipsDeletedHead` (functionality) | PASS: `processUpToRequestId(2)` skips the cancelled head and returns 500e6 shares / 500e6 assets |
| `test_patched_fifoAndLiquidityStopStillWork` (functionality) | PASS: FIFO kept, a cancelled mid-queue entry is skipped, a request short of liquidity still stops the head on it until liquidity arrives |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed queue. "Go to the fix" stops on the line that now skips the deleted
head instead of breaking.

## Sources

- [AuditVault finding #62968](https://github.com/Auditware/AuditVault/blob/main/findings/62968-cancelling-redeem-requests-permanently-blocks-the-withdrawal.md)
- [Cyfrin Accountable v2.0 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-16-cyfrin-accountable-v2.0.md)
- Reduced source: Accountable-Protocol `AccountableWithdrawalQueue.sol` @ `fc43546` — `_processUpToShares` / `_delete`
