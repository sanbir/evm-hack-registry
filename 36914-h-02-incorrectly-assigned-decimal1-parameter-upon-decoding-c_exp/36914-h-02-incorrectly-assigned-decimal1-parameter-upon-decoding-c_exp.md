# Basin — Incorrectly assigned `decimal1` in `decodeWellData`

> **Vulnerability classes:** arithmetic/decimal-mismatch · token-decimal-normalization
>
> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — wrong token1 decimals → severe LP/price misvaluation across Stable2 |
| **Protocol** | [Basin](https://basin.exchange/) — Stable2 well function |
| **Vulnerable code** | `Stable2.decodeWellData` second zero-check uses `decimal0` |
| **Finding** | Code4rena — Basin, 2024-07 · #36914 · [H-02] · reporter **rare_one** |
| **Report** | [code4rena.com/reports/2024-07-basin](https://code4rena.com/reports/2024-07-basin) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c.md) |
| **Compiler** | `^0.8.24` (PoC) |

## TL;DR

When well data encodes `decimal1 = 0` (meaning “default to 18”), the decoder checks `decimal0 == 0` instead of `decimal1 == 0`, so `decimal1` stays 0. Scaling token1 reserves by `10^(18-0)` massively overvalues token1 in `calcLpTokenSupply` and related swap math.

## The vulnerable code

```solidity
if (decimal0 == 0) {
    decimal0 = 18;
}
if (decimal0 == 0) { // @> VULN: should check decimal1
    decimal1 = 18;
}
```

## Root cause

Copy-paste error on the second zero-default branch. Judge confirmed high severity when decimal0 is non-zero and decimal1 needs the default.

## Diagrams

```mermaid
flowchart TD
    A["well data (6, 0)"] --> B[decodeWellData]
    B --> C{"if decimal0 == 0?"}
    C -- no --> D["decimal1 stays 0"]
    D --> E["scaleTo18(1e18, 0) = 1e36"]
    E --> F["LP ~1e36 vs correct 2e18"]
```

## Impact

Incorrect decimals feed every Stable2 pricing path (`calcLpTokenSupply`, `calcReserve`, `calcRate`, …) — direct economic mispricing.

## Fix

**Check decimal1, not decimal0, before defaulting decimal1 to 18.** The second zero-default
branch in `decodeWellData` now tests `decimal1 == 0`. That is the only change: the
`decimal0` branch, the `> 18` range check, the storage layout and the interface are as before.
This is the fix Basin shipped
([BeanstalkFarms/Basin commit 0143ccf](https://github.com/BeanstalkFarms/Basin/commit/0143ccf549b441962f459d370ed889b45c49e7d0)).

```diff
         if (decimal0 == 0) {
             decimal0 = 18;
         }
-        if (decimal0 == 0) { // @> VULN: checks decimal0 instead of decimal1 — so decimal1=0 is never coerced to 18
+        if (decimal1 == 0) { // FIX: check decimal1 itself, so decimal1=0 is coerced to 18 (Basin commit 0143ccf)
             decimal1 = 18;
         }
```

**Why it stops the exploit.** The run decodes well data `(6, 0)`. On the original code the
second branch tests `decimal0` (6), so `decimal1` stays 0 and `calcLpTokenSupply` scales the
1e18 token1 reserve by `10^18`: LP = 1e18 + 1e36 against the correct 2e18. With the fix the
branch tests `decimal1`, which is 0, so it becomes 18 and the decoder returns `[6, 18]`. The
run's check that the decoder left `decimal1` at 0 reverts with `vuln leaves decimal1 as 0`,
and on the same inputs the patched `calcLpTokenSupply` returns exactly 2e18, the same as the
correct `Stable2Fixed` decoder.

**Provenance.** The Code4rena warden recommended changing the condition to `decimal1 == 0`; the
sponsor confirmed the issue and Basin's "decimal fix" commit 0143ccf makes exactly that one-line
change in `src/functions/Stable2.sol`. The patch applies it to the reduced `Stable2` of this PoC;
the `Stable2Fixed` control contract and the `Exploit` are unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c.sol](patch/src/test/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c.sol);
[test/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c_patch.sol](test/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_wrongDecimal1OvervaluesToken1` (control, original code) | PASS: `decimal1` decoded as 0; LP 1e18 + 1e36 vs the correct 2e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `vuln leaves decimal1 as 0`; nothing recorded; decimals `[6, 18]`, LP 2e18 |
| `test_patched_decodeDefaultsEachZeroIndependently` (functionality) | PASS: `(6, 8)` → `[6, 8]`, `(0, 6)` → `[18, 6]`, `(0, 0)` → `[18, 18]`, `(6, 19)` reverts `InvalidTokenDecimals`; mixed 6/8-decimal reserves give LP 2e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed decoder. "Go to the fix" stops on the corrected `decimal1 == 0` check.

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c.md
- Report: https://code4rena.com/reports/2024-07-basin
- Repo@commit: code-423n4/2024-07-basin@7d5aacbb144d0ba0bc358dfde6e0cc913d25310e `src/functions/Stable2.sol`

Taxonomy: `[[decimal-mismatch]]` · `[[token-decimal-normalization]]` · `severity/high` · `sector/dex`
