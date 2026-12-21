# Forte Float128 — [H-05] Precision loss in toPackedFloat for mid-range mantissas

> **Vulnerability classes:** integer-bounds · precision-loss · math-is-safe · fix-arithmetic

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork,
> no RPC. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — up to **33 significant digits** permanently destroyed at encode time |
| **Protocol** | Forte Float128 solidity library |
| **Vulnerable code** | `Float128.toPackedFloat` — `isResultL` ignores digit count |
| **Bug class** | Precision loss / wrong format selection |
| **Finding** | Code4rena 2025-04-forte-float128-solidity-library · #55707 · **hecker_trieu_tien** |
| **Report** | [code4rena.com/reports/2025-04-forte-float128-solidity-library](https://code4rena.com/reports/2025-04-forte-float128-solidity-library) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa.md) |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Mantissas with **39–71 digits** sit between M-max (38) and L-min (72).
2. `toPackedFloat` decides M vs L from the **exponent alone**.
3. For `2^235` with exponent `-51`, the encoder force-downcasts to 38 digits and loses
   `608871777363092441300193790394368` of significance.

---

## The vulnerable code

```solidity
let isResultL := slt(MAXIMUM_EXPONENT, add(exponent, mantissaMultiplier)) // @> VULN
// FIX: isResultL := or(isResultL, gt(digitsMantissa, MAX_DIGITS_M))
```

---

## Root cause

Format selection ignores `digitsMantissa`. When `isResultL` stays false, the code divides
by `10^(digits-38)`, zeroing low-order digits that should have been kept in L form.

## Preconditions

- Mantissa in `(MAX_M_DIGIT_NUMBER, MIN_L_DIGIT_NUMBER)` and exponent low enough that
  `isResultL` remains false (finding PoC: `man = 2^235`, `expo = -51`).

## Attack walkthrough

1. Encode `2^235` at exponent `-51`.
2. Decode → 38-digit mantissa at exponent `-18`.
3. Reverse-normalize: recovered value **strictly less** than input by the concrete residue above.

## Diagrams

```mermaid
flowchart TD
  A["mantissa 2^235<br/>71 significant digits"] --> B["isResultL from exponent only"]
  B --> C["isResultL = false"]
  C --> D["divide by 10^33<br/>keep 38 digits"]
  D --> E["permanent precision loss"]
```

## Impact

`toPackedFloat` is the foundation of the library; lost digits poison subsequent `mul`,
`sqrt`, and comparisons — especially near the lower L boundary.

## Taxonomy (AuditVault)

- `[[integer-bounds]]` · `[[precision-loss]]` · `[[variant]]` · `[[math-is-safe]]` · `[[fix-arithmetic]]`

## Sources

- [AuditVault finding #55707](https://github.com/Auditware/AuditVault/blob/main/findings/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa.md)
- [Code4rena report](https://code4rena.com/reports/2025-04-forte-float128-solidity-library)
- Reduced from [code-423n4/2025-04-forte](https://github.com/code-423n4/2025-04-forte) `@f0d7904` / `src/Float128.sol` ~L1102

## Fix

**Force L-size encoding when the mantissa has more than 38 digits.** `toPackedFloat` now sets `isResultL` when the pre-adjust multiplier is non-negative, so a 39–71 digit mantissa is expanded to 72 digits instead of being divided down to 38. The rest of the encoder, `decode`, and `findNumberOfDigits` are unchanged. This is the fix Forte shipped ([float128 PR #42](https://github.com/Forte-Service-Company-Ltd/float128/pull/42), [commit d6da288](https://github.com/Forte-Service-Company-Ltd/float128/commit/d6da288a305e49d82b14276eaa7713d75fe823d8)): `let isResultL := or(iszero(negativeMultiplier), slt(MAXIMUM_EXPONENT, add(exponent, mantissaMultiplier)))`.

```diff
                     mantissaMultiplier := sub(digitsMantissa, MAX_DIGITS_M)
-                    // size chosen from exponent alone — digitsMantissa > MAX_DIGITS_M is ignored
-                    let isResultL := slt(MAXIMUM_EXPONENT, add(exponent, mantissaMultiplier)) // @> VULN: isResultL ignores digitsMantissa; mid-range (39-71 digit) mantissas force-downcast to M
-                    // FIX: isResultL := or(isResultL, gt(digitsMantissa, MAX_DIGITS_M))
+                    // FIX: Forte PR #42 forces L when the pre-adjust multiplier is non-negative (digits >= 38)
+                    let isResultL := or(iszero(and(TWO_COMPLEMENT_SIGN_MASK, mantissaMultiplier)), slt(MAXIMUM_EXPONENT, add(exponent, mantissaMultiplier)))
+                    // shipped form: or(iszero(negativeMultiplier), slt(...)); mul/div still uses the post-adjust multiplier
                     if isResultL {
                         mantissaMultiplier := sub(mantissaMultiplier, DIGIT_DIFF_L_M)
                         float := or(float, MANTISSA_L_FLAG_MASK)
```

**Why it stops the exploit.** `run()` still encodes `2^235` at exponent `-51`. That mantissa has 71 digits, so `mantissaMultiplier` is 33. The old check `slt(-18, -18)` stayed false and divided the mantissa by `10^33`, leaving a 38-digit M value and losing `608871777363092441300193790394368`. The patched check sees a non-negative multiplier, takes the L path, multiplies by 10, and stores a 72-digit mantissa at exponent `-52`. Reverse-normalizing recovers `2^235` exactly. The PoC then hits `require(digitsOut == 38)` and reverts with `buggy encode must force M-size (38 digits)`.

**Provenance.** Code4rena recommended `isResultL := or(isResultL, gt(digitsMantissa, MAX_DIGITS_M))`. Forte shipped the equivalent non-negative-multiplier test instead. This PoC already recomputes `negativeMultiplier` after the L adjustment for the mul/div branch, so the patch applies only the shipped `isResultL` expression. The write-up's earlier Fix snippet is the audit recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa.sol](patch/src/test/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa.sol); [test/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa_patch.sol](test/55707-h-05-precision-loss-in-topackedfloat-function-when-mantissa_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_h05_topackedfloat_precision_loss` (control, original code) | PASS: decode yields a 38-digit mantissa at exponent -18; reverse-normalize loses 608871777363092441300193790394368 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy encode must force M-size (38 digits)`; a direct encode of `2^235` at `-51` yields a 72-digit L mantissa at exponent -52 and reverse-normalizes to `2^235` |
| `test_patched_honestEncodesKeepPrecision` (functionality) | PASS: normalized M and L values stay put; a short mantissa still expands to 38 digits; `2^127` at `-19` and a negative `2^235` keep every digit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same encode against the fixed library. "Go to the fix" stops on the `isResultL` line that now forces L when the mantissa has more than 38 digits.
