# mloadPotentiallyPaddedValue returns the word it was supposed to mask

> **Vulnerability classes:** vuln/logic/variable-shadow · vuln/data/memory-read

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A word of 0xFFFFFFFF is returned unchanged. The mask clears it to 0xFFFFFF00, so the low byte 0xFF leaks through |
| **Vulnerable contract** | `Loader.load` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | An inner `let value` shadows the return variable, so the shift-and-mask is discarded |

```mermaid
flowchart TD
    A["load is called with 0xFFFFFFFF and a shift of 8"] --> B["The inner value is shifted to 0xFFFFFF00"]
    B --> C["VULN the return variable is still 0xFFFFFFFF"]
    C --> D["The caller receives the unmasked word"]
    B --> E["Control writes the mask back to the return variable"]
    E --> F["The caller receives 0xFFFFFF00"]
```

## TL;DR

`mloadPotentiallyPaddedValue` loads a word and, when the read crosses `memoryBound`, shifts it so the bytes past the bound are zero. The shift is assigned to a new `let value` inside the `if`. That inner variable shadows the return variable, so the function returns the original word.

A word of `0xFFFFFFFF` with a shift of 8 should come back as `0xFFFFFF00`. The function returns `0xFFFFFFFF`. The low byte `0xFF` is the part the mask cleared. The control returns `0xFFFFFF00`.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
value = word;
if (shift > 0) {
    uint256 inner = (value >> shift) << shift;
    masked = inner;
}
returned = value; // @> VULN: the masked inner value is not written back to the return variable
```

## Impact

Callers of the helper see bytes that sit past the memory bound. Here the returned word keeps `0xFF` that the mask had cleared.

## Fix

**Assign the masked word to the return variable.** After the mask is computed, `load` writes it back to `value` when the shift is non-zero. Storage layout and the external interface are unchanged. This is the fix Matter Labs shipped ([era-contracts commit 9c5d76b](https://github.com/matter-labs/era-contracts/commit/9c5d76b02c13cafb8d075d36f4ac3d7e754c71c8)): the Yul helper assigns the shift-and-mask to the return variable instead of a shadowing `let value`.

```diff
             uint256 inner = (value >> shift) << shift;
             masked = inner;
         }
+        if (shift > 0) value = masked; // FIX: assign the mask to the return variable
         returned = value; // @> VULN: the masked inner value is not written back to the return variable
         leaked = returned - masked;
         seen = word;
```

**Why it stops the exploit.** The run calls `load(0xFFFFFFFF, 8)`. The mask still computes `0xFFFFFF00`, and that word is now written to `value`, so `load` returns `0xFFFFFF00`. The run's check that it got the unmasked word (`require(out == WORD, "full word returned")`) reverts, the whole run is rolled back, and the sink holds 0 LEAKED. A call with shift 0 still returns the original word.

**Provenance.** OpenZeppelin's recommendation was to assign the adjusted value directly to the return variable, without a shadowing `let`. Matter Labs shipped that change in [PR 1384](https://github.com/matter-labs/era-contracts/pull/1384). This PoC keeps the inner local as the model of that shadowing; the added assignment is the same write-back to the return variable.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot.sol](patch/src/test/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot.sol); [test/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot_patch.sol](test/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_returns_the_unmasked_word` (control, original code) | PASS: return `0xFFFFFFFF`, mask `0xFFFFFF00`, sink credited `0xFF` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `full word returned`; loader and marker deploys rolled back; a fresh `load(0xFFFFFFFF, 8)` returns `0xFFFFFF00` |
| `test_patched_loadMasksPaddedWord` (functionality) | PASS: shift 8 returns `0xFFFFFF00` with leaked 0; shift 0 returns `0xFFFFFFFF` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed loader. "Go to the fix" stops on the assignment that writes the masked word to `value`.

## How to reproduce

```bash
cd 56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot_exp
forge test -vv
```

`test_exploit_returns_the_unmasked_word` asserts the return is `0xFFFFFFFF` and the mask was `0xFFFFFF00`. `test_control_returns_the_masked_word` asserts `0xFFFFFF00`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot.md
- OpenZeppelin report: zkSync EVM emulator
