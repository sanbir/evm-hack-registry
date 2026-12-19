# Ajna Protocol — PositionManager's `moveLiquidity` freezes LP via wrong deposit time

> **Vulnerability classes:** impact/loss-of-funds/locked-funds · frozen-funds
>
> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — moved LP permanently frozen when destination bucket is bankrupt vs stale depositTime |
| **Protocol** | [Ajna Protocol](https://www.ajna.finance/) — PositionManager |
| **Vulnerable code** | `toPosition.depositTime = vars.depositTime` (source copy) |
| **Bug class** | Incorrect time inheritance across bucket bankruptcy |
| **Finding** | Code4rena — Ajna, 2023-05 · #20070 · [H-02] · reporter **hyh** |
| **Report** | [code4rena.com/reports/2023-05-ajna](https://code4rena.com/reports/2023-05-ajna) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti.md) |
| **Compiler** | `^0.8.24` (PoC) |

## TL;DR

1. `moveLiquidity` copies `fromPosition.depositTime` onto `toPosition`.
2. Destination bucket may have `bankruptcyTime > from.depositTime`.
3. Pool-side LenderActions renews deposit time past bankruptcy; PositionManager does not.
4. `redeemPositions` then reverts `BucketBankrupt` — moved funds frozen.

## The vulnerable code

```solidity
// update position deposit time to the from bucket deposit time
toPosition.depositTime = vars.depositTime; // @> VULN
```

## Root cause

Source deposit time is a valid liveness certificate only for the source bucket. Copying it to an arbitrary destination ignores that bucket's bankruptcy clock. LenderActions already computes the correct destination time; PositionManager does not.

## Attack walkthrough

1. Healthy LP at fromIndex with depositTime=100.
2. toIndex has bankruptcyTime=500.
3. After move, PositionManager stamps depositTime=100; pool would use 501.
4. redeem reverts because 100 <= 500.

## Diagrams

```mermaid
sequenceDiagram
    participant O as Owner
    participant PM as PositionManager
    participant P as Pool
    O->>PM: moveLiquidity(from healthy, to bankrupt)
    PM->>P: moveQuoteToken (pool sets depositTime=bankruptcy+1)
    PM->>PM: toPosition.depositTime = from.depositTime (stale)
    O->>PM: redeemPositions(toIndex)
    Note over PM: depositTime <= bankruptcyTime - revert BucketBankrupt
```

## Impact

Permanent loss of access to moved LP whenever destination bankruptcy exceeds the copied source deposit time — a common operation with no exotic prerequisites.

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti.md
- Report: https://code4rena.com/reports/2023-05-ajna
- Repo@commit: code-423n4/2023-05-ajna@276942bc2f97488d07b887c8edceaaab7a5c3964

Taxonomy: `[[frozen-funds]]` · `[[locked-funds]]` · `severity/high` · `sector/lending`

## Fix

**Read the destination deposit time from the pool.** After `moveQuoteToken`, `moveLiquidity` reads `pool.lenderInfo` for the destination bucket and stores that deposit time. Storage layout and the external interface are unchanged. This is the fix Ajna shipped ([ajna-core commit 7e35f4a](https://github.com/ajna-finance/ajna-core/commit/7e35f4acfca641819b7018ddff9adf63c072238d)).

```diff
-        // update position deposit time to the from bucket deposit time
-        positions[params_.tokenId][params_.toIndex].depositTime = vars_depositTime; // @> VULN: copies source depositTime; ignores destination bucket bankruptcy
-        // FIX: (, vars_depositTime) = pool.lenderInfo(params_.toIndex, address(this));
-        //      toPosition.depositTime = vars_depositTime;
+        // update position deposit time with the renewed to bucket deposit time
+        (, vars_depositTime) = pool.lenderInfo(params_.toIndex, address(this));
+        positions[params_.tokenId][params_.toIndex].depositTime = vars_depositTime;
```

**Why it stops the exploit.** The attack moves 50 LP from index 1000 (`depositTime` 100, source bankruptcy 0) into index 2000 (`bankruptcyTime` 500). The pool records lender deposit time 501. The patched position stores 501, so `run()`'s check that the time is still 100 reverts with `stale depositTime copied` and the move rolls back. The 50 LP stays on index 1000, and `redeemPositions` is never called. An honest move into that bankrupt bucket keeps deposit time 501, which is past bankruptcy, and `redeemPositions` succeeds. A destination with no bankruptcy still keeps deposit time 100.

**Provenance.** Ajna's [PR 815](https://github.com/ajna-finance/ajna-core/pull/815) commit `7e35f4a` is this read: `lenderInfo(params_.toIndex, address(this))` after the move. Later commits on that PR also reset LP for finding 179 (H-09); this patch does not include that. hyh's Code4rena recommendation is the same line, and ith-harvey confirmed it. The synthetic `PositionManager` already holds a `MockPool pool` and has no `toPosition` local, so the read is `pool.lenderInfo` into `vars_depositTime`. The NatSpec above `moveLiquidity` is updated to match; the file header still describes the original bug.

**Verified with Foundry.** The patched copy is
[patch/src/test/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti.sol](patch/src/test/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti.sol);
[test/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti_patch.sol](test/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti_patch.sol)
runs the same `Exploit` against it.

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_staleDepositTimeFreezesMovedLP` (control, original code) | PASS: destination depositTime 100, pool time 501, redeem bricked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stale depositTime copied`; 50 LP stays on index 1000 and the source position still redeems |
| `test_patched_bankruptDestinationStaysRedeemable` (honest move into a bankrupt bucket) | PASS: deposit time 501, matches the pool, `redeemPositions` succeeds |
| `test_patched_healthyDestinationKeepsDepositTime` (no destination bankruptcy) | PASS: deposit time stays 100, `redeemPositions` succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `PositionManager`. "Go to the fix" stops on the `lenderInfo` read that loads deposit time 501.
