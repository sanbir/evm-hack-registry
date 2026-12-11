# Remora — resolveUser lock migration can be griefed to extend lock duration

> **Vulnerability classes:** vuln/dos/griefing · vuln/logic/ordering · vuln/timestamp

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_exp.sol](test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `sector/governance` · `sector/stable` · genome: `griefing` · `temporary` · `frontrun-exposure` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — frontrun donation to `newAddress` plants a fresh lock that blocks all migrated matured locks until the donation expires |
| **Protocol** | [Remora Dynamic Tokens](https://github.com/remora-projects/remora-dynamic-tokens) |
| **Vulnerable code** | `LockUpManager._newAccountSameLocks` append-only migration + `availableTokens` short-circuit |
| **Bug class** | Ordering grief / frontrun during investor resolve |
| **Finding** | Cyfrin — Remora Dynamic Tokens v2.1, 2025-10-22 · #63779 · reporter **0xStalin** |
| **Report** | [Cyfrin Remora report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve.md) |
| **Status** | Fixed at commit `3d6d874`. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `resolveUser` migrates locks by **appending** old locks after any locks already on `newAddress`.
2. `availableTokens` stops at the first unexpired entry.
3. A frontrun transfer/donation to `newAddress` plants a fresh lock at the front.
4. All migrated (already matured) locks stay blocked until the grief lock expires.
5. HARM: `availableTokens(newUser) == 0` even though a migrated lock is fully matured.

---

## The vulnerable code

```solidity
newData.tokenLockUp[newData.endInd++] =
    oldData.tokenLockUp[oldData.startInd + i]; // @> VULN: append-only
// ...
} else {
    break; // @> VULN: short-circuit on first unexpired lock
}
```

**Fix:** merge locks ordered by `time` (or prevent `newAddress` from holding tokens before resolve).

---

## Root cause

Migration assumes `newAddress` has no prior locks (or that append preserves chronological order). Combined with short-circuit unlock, a single newer front entry freezes older matured ones.

---

## Preconditions

- Old user has matured locks.
- Attacker can transfer/donate 1 token to `newAddress` before `resolveUser`.

---

## Attack walkthrough

1. Old user has 4 locks; one is fully matured.
2. Griefer donates 1 token to `newAddress` (fresh lock at `now`).
3. Admin calls `resolveUser(old, new)` — appends old locks after the grief lock.
4. `availableTokens(new) == 0` despite a matured migrated entry.

---

## Diagrams

```mermaid
flowchart TD
    G["Grief donation lock at now"] --> FRONT["Front of newUser ring"]
    M1["Matured lock from oldUser"] --> BACK["Appended after grief"]
    M2["Other old locks"] --> BACK
    FRONT --> SC["availableTokens short-circuits"]
    SC --> ZERO["available = 0"]
```

---

## Impact

Investor funds remain locked far longer than their original lock schedule after a legitimate address resolve — a griefing / temporary freeze of migrated balances.

---

## Fix

**Merge migrated locks into the new address's locks in lock-time order.** `_newAccountSameLocks`
no longer appends the old address's locks after whatever `newAddress` already holds: it merges the
two lists (each already ordered by `time`) from the back, so every lock ends up in time order.
Storage layout, the external interface and the first-unexpired-lock short-circuit in
`availableTokens` / `_unlockTokens` are unchanged.

```diff
     function _newAccountSameLocks(address oldAddress, address newAddress) internal {
         UserData storage oldData = _userData[oldAddress];
         UserData storage newData = _userData[newAddress];
-        // @audit => locks from `oldAddress` are appended after the existing locks of the `newAddress`
+        // FIX: merge the locks of `oldAddress` into the locks of `newAddress` ordered by `time`
+        // (both lists are already time-ordered), filling from the back, so a fresh lock that was
+        // already on `newAddress` can never sit in front of an older, matured migrated lock
         uint16 len = oldData.endInd - oldData.startInd;
-        for (uint16 i = 0; i < len; ++i) {
-            // FIX: merge-sort / insert by time so matured locks stay ahead of fresh ones
-            newData.tokenLockUp[newData.endInd++] =
-                oldData.tokenLockUp[oldData.startInd + i]; // @> VULN: append-only migration — no reorder by lock time
+        uint16 n = newData.endInd; // `newAddress` entries not yet placed: [startInd, n)
+        uint16 k = n + len; // write cursor, moving from the back
+        newData.endInd = k;
+        while (len > 0) {
+            LockupEntry memory oldEntry = oldData.tokenLockUp[oldData.startInd + len - 1];
+            --k;
+            if (n > newData.startInd && newData.tokenLockUp[n - 1].time > oldEntry.time) {
+                --n;
+                newData.tokenLockUp[k] = newData.tokenLockUp[n]; // FIX: the newer existing lock moves back
+            } else {
+                newData.tokenLockUp[k] = oldEntry; // FIX: the migrated lock lands in time order
+                --len;
+            }
         }
         newData.tokensLocked += oldData.tokensLocked;
```

**Why it stops the exploit.** The grief relies on the donated lock (time = now) sitting in front
of the migrated locks. The merge sees that the donation is newer than every migrated lock, moves it
from index 0 to index 4, and writes the four old locks in front of it, oldest first. After
`resolveUser` the fully matured lock is first in line, so `availableTokens(newUser)` is 1 instead
of 0 and the PoC's own harm check reverts with `grief failed: matured locks still available`.
Replayed step by step, the migrated locks unlock one per quarter (1, 2, 3, 4 available) and the
donation only at its own expiry (5).

**Provenance.** Cyfrin's recommended mitigation: reorder the migrated locks by `time` instead of
appending them. Remora's own fix ([commit 3d6d874](https://github.com/remora-projects/remora-dynamic-tokens/commit/3d6d87430bbabb16afce37e5cbfe968093fc2d24),
not publicly viewable) took a different route: per Cyfrin's verification note, `resolveUser` now
moves the old address's document signatures to `newAddress` instead of requiring `newAddress` to
have signed first, so `newAddress` cannot receive tokens, and therefore cannot hold a lock, before
the resolve. This reduced model has no signature gating (`mintLocked` and `transfer` are open), so
that fix cannot be reproduced here, and a "`newAddress` must hold no locks" check would only turn
the grief into a permanent block on `resolveUser`. The patch therefore implements the audit
recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve.sol](patch/src/test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve.sol);
[test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_patch.sol](test/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63779-migrating-the-existing-locks-for-an-investor-when-is-resolve_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `availableTokens(newUser) == 0` with a matured lock trapped behind the donation; 5 locks |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `grief failed: matured locks still available`; replayed, the matured lock is first, 1 token available, then 2, 3, 4 per quarter and 5 after a year |
| `test_patched_cleanResolveKeepsScheduleAndTransfers` (functionality) | PASS: clean resolve keeps lock order and amounts; the matured 2 tokens transfer out, 3 stay locked |
| `test_patched_mergeInterleavesExistingLocks` (functionality) | PASS: existing locks at t=200, 400 interleave with migrated t=100, 300, 500; 13 of 36 available at t=350 + 1 year |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LockUpManager`. "Go to the fix" stops where the merge moves the
donated lock behind the migrated ones.

---

## Sources

- [AuditVault finding #63779](https://github.com/Auditware/AuditVault/blob/main/findings/63779-migrating-the-existing-locks-for-an-investor-when-is-resolve.md)
- [Cyfrin Remora Dynamic Tokens v2.1](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md)
- Fix: [remora-dynamic-tokens@3d6d874](https://github.com/remora-projects/remora-dynamic-tokens/commit/3d6d87430bbabb16afce37e5cbfe968093fc2d24)
