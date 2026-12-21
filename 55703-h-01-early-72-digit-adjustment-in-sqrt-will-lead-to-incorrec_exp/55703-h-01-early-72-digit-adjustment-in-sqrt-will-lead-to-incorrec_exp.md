# Forte Float128 — [H-01] Early 72-digit adjustment in sqrt wrong exponent

> **Vulnerability classes:** integer-bounds · variant · misassumption/math-is-safe

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork,
> no RPC. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — sqrt of large floats returns a value **10× too small** (exponent off-by-one) |
| **Protocol** | Forte Float128 solidity library |
| **Vulnerable code** | `Float128.sqrt` large-number branch — digit trim before exponent halve |
| **Bug class** | Incorrect operation order / integer-division loss |
| **Finding** | Code4rena 2025-04-forte-float128-solidity-library · #55703 · **0xcrazyboy999** |
| **Report** | [code4rena.com/reports/2025-04-forte-float128-solidity-library](https://code4rena.com/reports/2025-04-forte-float128-solidity-library) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec.md) |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Large-path `sqrt` computes a 73-digit `rMan` via `Uint512.sqrt512`.
2. The code trims to 72 digits (`rMan /= 10; ++rExp`) **before** `rExp /= 2`.
3. Integer division drops the `+1` (`2195/2 = 1097` instead of `1098`) → result is **10× too small**.

---

## The vulnerable code

```solidity
if (rMan > MAX_L_DIGIT_NUMBER) {
    rMan /= BASE;
    ++rExp;
}
rExp = (rExp) / 2; // @> VULN: halve AFTER 73-digit trim
```

**Fix:** halve first, then trim:

```diff
+ rExp = (rExp) / 2;
  if (rMan > MAX_L_DIGIT_NUMBER) {
      rMan /= BASE;
      ++rExp;
  }
- rExp = (rExp) / 2;
```

---

## Root cause

Halving and digit-normalization do not commute under integer division. Incrementing
`rExp` then dividing by 2 loses the carry that should survive into the final exponent.

## Preconditions

- Input large enough to take the `Uint512` sqrt path with a 73-digit intermediate mantissa
  (finding PoC: real value `3.82e2338`).

## Attack walkthrough

1. Build post-parity intermediates for the PoC float (`aMan` 73 digits, `aExp = 2266`).
2. Run the buggy large path → exponent **1097**.
3. Run the fixed order → exponent **1098**, same mantissa.
4. Harm: off-by-one exponent = 10× magnitude error.

## Diagrams

```mermaid
flowchart TD
  A["rMan has 73 digits<br/>rExp = 2194"] --> B["trim: rMan/=10; ++rExp<br/>rExp = 2195"]
  B --> C["halve: rExp = 2195/2 = 1097"]
  C --> D["BUGGY result 10x too small"]
  A --> E["FIX: halve first<br/>rExp = 1097"]
  E --> F["then trim: ++rExp -> 1098"]
  F --> G["CORRECT magnitude"]
```

## Impact

Any protocol using Float128 `sqrt` on large values (prices, rates, geometric means)
gets a systematically wrong result — not rounding dust, a full order-of-magnitude error.

## Taxonomy (AuditVault)

- `[[integer-bounds]]` · `[[variant]]`

## Sources

- [AuditVault finding #55703](https://github.com/Auditware/AuditVault/blob/main/findings/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec.md)
- [Code4rena report](https://code4rena.com/reports/2025-04-forte-float128-solidity-library)
- Reduced from [code-423n4/2025-04-forte](https://github.com/code-423n4/2025-04-forte) `@f3a4c51` / `src/Float128.sol` L735–L742

## Fix

**Halve the sqrt exponent before the 73-digit mantissa trim.** `sqrtLargePath` now does
`rExp = (rExp) / 2` first, then the existing `rMan > MAX_L_DIGIT_NUMBER` trim. Storage
layout and the external interface are unchanged. `sqrtLargePathFixed` is left as the
original control path. This is the fix Forte shipped
([float128 commit 26dbc57](https://github.com/Forte-Service-Company-Ltd/float128/commit/26dbc573ec7524b0d79137e14ad9ff4e6f8b1d24)).

```diff
         unchecked {
-            // ---- verbatim Float128.sqrt L738–L742 (buggy order) ----
+            // ---- Float128.sqrt large path (Forte 26dbc57): halve, then trim ----
+            rExp = (rExp) / 2; // FIX: halve BEFORE the 73-digit trim so ++rExp is kept
             if (rMan > MAX_L_DIGIT_NUMBER) {
                 rMan /= BASE;
                 ++rExp;
             }
-            rExp = (rExp) / 2; // @> VULN: halve AFTER 73-digit trim; integer div drops the +1 (2195/2=1097, not 1098)
-            // FIX: rExp = (rExp) / 2;  THEN  if (rMan > MAX_L) { rMan /= BASE; ++rExp; }
-            // ---- end blamed block; residual L→M downscale kept for fidelity ----
+            // 2194/2 = 1097, then ++rExp -> 1098 for the PoC input
+            // ---- end adjustment; residual L→M downscale kept for fidelity ----
             if (rExp <= MAXIMUM_EXPONENT - int256(DIGIT_DIFF_L_M)) {
```

**Why it stops the exploit.** The PoC feeds post-parity intermediates `aMan` (73 digits)
and `aExp = 2266`. `sqrt512` returns a 73-digit `rMan` and `rExp` is 2194. After the
reorder, 2194 / 2 = 1097, then the trim increments the exponent to 1098 with the same
72-digit mantissa `195448202856920636357880189105054200888773427974465741390571759690634834`.
`run()` still requires `buggyExp == 1097`, so it reverts with `buggy exponent` and the
10×-too-small result is never accepted.

**Provenance.** Code4rena H-01 recommended moving `rExp = (rExp) / 2` above the
`MAX_L_DIGIT_NUMBER` trim
([report](https://code4rena.com/reports/2025-04-forte-float128-solidity-library)).
Forte shipped that same two-line move in
[PR #34](https://github.com/Forte-Service-Company-Ltd/float128/pull/34)
(merge `26dbc573ec7524b0d79137e14ad9ff4e6f8b1d24`). The patch applies only that
reorder to this PoC's `sqrtLargePath`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec.sol](patch/src/test/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec.sol);
[test/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec_patch.sol](test/55703-h-01-early-72-digit-adjustment-in-sqrt-will-lead-to-incorrec_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_h01_sqrt_exponent_off_by_one` (control, original code) | PASS: buggy exponent 1097, control 1098 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy exponent`; patched exponent 1098, mantissa unchanged |
| `test_patched_sqrtLargePathStillWorks` (functionality) | PASS: patched `sqrtLargePath` matches `sqrtLargePathFixed` on the PoC input (exponent 1098) and on a second large-path input |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed large-path sqrt. "Go to the fix" stops on the `rExp = (rExp) / 2`
line that now runs before the 73-digit trim.
