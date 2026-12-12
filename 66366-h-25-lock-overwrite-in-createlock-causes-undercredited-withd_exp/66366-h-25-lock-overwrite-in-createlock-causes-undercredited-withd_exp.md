# Regnum Aurum: createLock overwrites the user and withdraw pays only the latest amount

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Two 1000 RAAC debits, one 1000 RAAC withdrawal. 1000 RAAC stays in veRAAC |
| **Vulnerable contract** | `VeRAACToken.createLock` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Per-user lock struct is replaced while totalLocked keeps both amounts |

## TL;DR

`LockManager.createLock` writes `state.locks[user] = newLock` on every call and still does `state.totalLocked += amount`. Finding 66366 is this bug. A user who locks 1000 RAAC twice is debited 2000 and stored as 1000. `withdraw` pays the stored amount. 1000 RAAC remains in the contract with no lock record. Duration 0 makes the lock mature immediately, which is this playground's stand-in for the report's `time.increase`. The overwrite does not depend on that gap.

## Background

Pashov Audit Group's 6 May 2025 Regnum Aurum review, finding H-25. AuditVault ingested the same report as 66366. The blamed lines are `LockManager.sol` 298 and 299. The accompanying Hardhat test locks 1000, waits out the duration, locks 1000 again, and withdraws only 1000. The fix is to revert when `locks[user].amount` is already nonzero.

## The vulnerable code

```solidity
Lock memory newLock = Lock({amount: amount, start: start, end: end, exists: true});
_lockState.locks[user] = newLock; // @> VULN: replaces any existing lock instead of adding to it
// FIX: if (_lockState.locks[user].amount != 0) revert LockFound();
_lockState.totalLocked += amount;
```

The contract's `FINDING` constant is `66366`, so this copy is not the sibling id. A guarded `VeRAACToken` reverts the second `lock` with `LockFound` and keeps a single 1000 debit.

## Root cause

The per-user record is a single struct, not a sum. The assignment replaces `amount`. The global total is updated as if the previous amount were still there. `withdraw` trusts the struct, so it cannot return both debits.

## Preconditions

- The user holds at least 2000 RAAC and approves veRAAC.
- `lock` does not reject an existing position. This build uses `guardSecondLock = false`.
- Duration is 0, so `end == block.timestamp` and `withdraw` is allowed in the same transaction.

## Attack walkthrough

1. `lock(1000, 0)` pulls 1000 RAAC and stores a lock of 1000.
2. The assignment writes the whole struct. `totalLocked` becomes 1000.
3. `lock(1000, 0)` pulls another 1000. The stored amount is still 1000. The token balance on veRAAC is 2000.
4. `withdraw` transfers `locks[user].amount`, which is 1000, and subtracts that from `totalLocked`.
5. The user holds 1000 RAAC. The contract still holds 1000 RAAC.

## Diagrams

```mermaid
flowchart TD
    A["User locks 1000 RAAC"] --> B["VULN locks user is replaced by the new struct"]
    B --> C["totalLocked still adds the amount"]
    C --> D["User locks 1000 again"]
    D --> E["Stored amount is 1000 and the token balance is 2000"]
    E --> F["withdraw pays 1000 and 1000 stays stuck"]
```

## Impact

The user paid 2000 RAAC and can withdraw 1000. The other 1000 sits in veRAAC with `getLockPosition.amount` equal to zero after the withdrawal, because the record was deleted. There is no second lock to claim it. The guarded control reverts the second lock and leaves only the first 1000 in the contract.

## Remediation

At the start of `lock`, read `locks[msg.sender]` and revert with `LockFound` when `amount` is not zero. That is the diff in the report. Do not write a new struct over a live one.

## Fix

**Revert in createLock when the user already has a lock.** `createLock` reads
`locks[user].amount` before the assignment and reverts with `LockFound` when it is nonzero. That
is the only change: the storage layout, the interface, `lock`, `withdraw` and the
`guardSecondLock` flag are as before.

```diff
         Lock memory newLock = Lock({amount: amount, start: start, end: end, exists: true});
-        _lockState.locks[user] = newLock; // @> VULN: replaces any existing lock instead of adding to it
-        // FIX: if (_lockState.locks[user].amount != 0) revert LockFound();
+        if (_lockState.locks[user].amount != 0) revert("LockFound"); // FIX: never write a new lock over a live one
+        _lockState.locks[user] = newLock;
         _lockState.totalLocked += amount; // @beat:total
     }
```

**Why it stops the exploit.** The harm needs a second `lock` to replace the first record while
both debits stay in veRAAC. With the fix the first `lock(1000, 0)` is recorded as before, and the
second call reverts with `LockFound` inside `createLock`. The revert undoes the second
`transferFrom`, and because `run()` does not catch it, the whole run: veRAAC holds 0 RAAC,
`totalLocked` is 0 and no lock is recorded. Doing the same two locks directly, the second one
reverts, veRAAC holds exactly the one 1000 RAAC debit, and `withdraw` returns all of it.

**Provenance.** Pashov Audit Group's recommendation for H-25: disallow multiple locks per user by
reverting with `LockFound` when `locks[msg.sender].amount != 0`. The report puts the check at the
top of `veRAACToken.lock()`; the patch puts the same check in `createLock`, the function the
finding blames, right before the write it protects. In the audited code `createLock` is an
internal `LockManager` function called only from `lock()`, so the two placements are equivalent;
in this PoC `createLock` is public, so the check there covers every path. No fix commit for this
finding is public (the audited repository is not public). The Pashov report linked under Sources
has since been removed from pashov/audits and returns 404 (the repository now holds only later
Regnum Aurum reviews); the finding text is preserved in AuditVault. Finding 66187 is the same H-25
ingested twice and has the same patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd.sol](patch/src/test/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd.sol);
[test/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd_patch.sol](test/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_second_lock_overwrites_and_withdraw_underpays` (control, original code) | PASS: 2000 RAAC debited, withdraw returns 1000, 1000 RAAC stuck |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `LockFound`; veRAAC holds 0 RAAC, `totalLocked` 0; a direct second lock also reverts and withdraw returns the full 1000, 0 left behind |
| `test_patched_lockWithdrawRelockStillWork` (functionality) | PASS: two users lock, the timed lock withdraws only after 30 days, relock after withdraw works, `totalLocked` matches the balance, everyone gets their RAAC back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed veRAAC. "Go to the fix" stops on the check in `createLock` that
refuses the second lock.

## How to reproduce

```bash
cd 66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd_exp
forge test -vv
```

`test_second_lock_overwrites_and_withdraw_underpays` asserts 1000 RAAC stuck, 1000 returned, and `FINDING` equal to `66366`. `test_control_second_lock_reverts` expects `LockFound` and a single 1000 debit. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Blamed lines: `LockManager.sol` `state.locks[user] = newLock` and `state.totalLocked += amount`, as quoted in the finding.
