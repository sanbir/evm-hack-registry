# Forte Float128 — [H-02] Sqrt silently stops the entire call frame on packed 0

> **Vulnerability classes:** integer-bounds · logic/wrong-condition · impact/dos/selective · misassumption/math-is-safe

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork,
> no RPC. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `sqrt(0)` terminates the whole call frame with empty success; post-sqrt logic never runs |
| **Protocol** | Forte Float128 solidity library |
| **Vulnerable code** | `Float128.sqrt` zero guard — Yul `stop()` |
| **Bug class** | Wrong control-flow primitive (`stop` vs `return 0`) |
| **Finding** | Code4rena 2025-04-forte-float128-solidity-library · #55704 · **0xpetern** |
| **Report** | [code4rena.com/reports/2025-04-forte-float128-solidity-library](https://code4rena.com/reports/2025-04-forte-float128-solidity-library) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow.md) |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Mathematically, `sqrt(0) = 0`.
2. Float128 uses assembly `stop()` on packed zero — equivalent to `return(0,0)` for the **entire call frame**.
3. Because `sqrt` is `internal pure`, it is inlined: any protocol function that calls `sqrt(0)` then settles/transfers **silently skips** the rest while still reporting success to its caller.

---

## The vulnerable code

```solidity
if iszero(a) {
    stop() // @> VULN: ends the whole call frame
}
```

**Fix:**

```diff
  if iszero(a) {
-     stop()
+     r := 0
+     leave
  }
```

---

## Root cause

`stop()` is not a function-local return. It aborts the current message call with empty
returndata. Inlined into a protocol external function, that kills settlement code that
follows `sqrt`.

## Preconditions

- A call path invokes `sqrt` with packedFloat `0` (e.g. empty balance, zero rate).

## Attack walkthrough

1. Non-zero control path: guard falls through, settlement flag set.
2. Zero path: `stop()` succeeds the subcall with **empty** returndata.
3. Settlement body never runs (`settled` stays false) — silent partial execution.

## Diagrams

```mermaid
sequenceDiagram
  participant P as Protocol.computeAndSettle
  participant S as Float128.sqrt inlined
  P->>S: a = 0
  Note over S: stop equals return 0,0
  S-->>P: empty success
  Note over P: settlement body never runs
```

## Impact

Financial protocols that call `sqrt` mid-function can leave state half-updated or skip
payouts without a revert — hard-to-debug silent failures.

## Taxonomy (AuditVault)

- `[[integer-bounds]]` · `[[logic/wrong-condition]]` · `[[impact/dos/selective]]` · `[[misassumption/math-is-safe]]`

## Sources

- [AuditVault finding #55704](https://github.com/Auditware/AuditVault/blob/main/findings/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow.md)
- [Code4rena report](https://code4rena.com/reports/2025-04-forte-float128-solidity-library)
- Reduced from [code-423n4/2025-04-forte](https://github.com/code-423n4/2025-04-forte) `@4d6694f` / `src/Float128.sol` ~L712

## Fix

**Return packed 0 from sqrt instead of stopping the call frame.** On packedFloat `0`, the inlined `sqrt` now assigns `r = 0` and continues into settlement. Storage layout and the external interface of `computeAndSettle` are unchanged. This is the fix Forte shipped ([float128 PR #36](https://github.com/Forte-Service-Company-Ltd/float128/pull/36), [commit c81dcea](https://github.com/Forte-Service-Company-Ltd/float128/commit/c81dcea8e0cebdcc23036d77648982cc8531aab2)): `if (packedFloat.unwrap(a) == 0) return a;` and delete the `stop()` branch.

```diff
-        // Zero path isolated so the @> STOP line is only executed for a == 0
-        // (mirrors the real `if iszero(a) { stop() }` branch body).
+        // Zero path isolated so the FIX line is only executed for a == 0
+        // (mirrors Forte PR #36: `if (packedFloat.unwrap(a) == 0) return a;`).
+        // Inlined into this consumer, returning from sqrt means continue to settlement.
         if (a == 0) {
-            assembly {
-                stop() // @> VULN: stop() ends the whole call frame; should be `r := 0; leave`
-                // FIX: r := 0; leave
-            }
+            r = 0; // FIX: sqrt(0) returns packed 0; do not stop() the call frame
+            // leave is wrong here: it would exit computeAndSettle and skip settlement
+            // (the real library's `return a` only leaves sqrt, then the caller continues)
         }
```

**Why it stops the exploit.** `run()` still calls `computeAndSettle(0)`. The zero path no longer executes `stop()`, so the call returns a 32-byte word and `settled` becomes true. The PoC then hits `require(retZ.length == 0)` and reverts with `stop() returns empty data, not packed 0`. A direct `computeAndSettle(0)` on the patched oracle succeeds, returns `0`, and sets `settled`.

**Provenance.** Code4rena recommended `r := 0; leave` inside `Float128.sqrt`. Forte shipped the Solidity early return instead. The write-up's earlier Fix snippet is that audit recommendation. Copying `leave` into this PoC would be wrong: `sqrt` is inlined into `computeAndSettle`, so `leave` would exit the consumer and still skip settlement. The patch maps the shipped `return a` onto the inlined body.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow.sol](patch/src/test/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow.sol); [test/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow_patch.sol](test/55704-h-02-sqrt-function-silently-reverts-the-entire-control-flow_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_h02_sqrt_zero_silent_stop` (control, original code) | PASS: `computeAndSettle(0)` succeeds with empty returndata and `settled` stays false |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stop() returns empty data, not packed 0`; a follow-up `computeAndSettle(0)` returns 0 and sets `settled` |
| `test_patched_zeroAndNonZeroStillSettle` (functionality) | PASS: non-zero and zero both settle; a negative packed float still reverts with `float128: squareroot of negative` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed oracle. "Go to the fix" stops on the zero path that now writes `r = 0` and continues.
