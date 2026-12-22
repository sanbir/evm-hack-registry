# Licredity — swap-and-pop without index fix-up corrupts Position fungibles

> **Vulnerability classes:** vuln/data-structure/stale-index · vuln/accounting/desync · impact/incorrect-health

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl_exp.sol](test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — removing one fungible can silently drop another from the position's enumeration array while leaving a ghost balance in the mapping; appraisal that walks `fungibles[]` under-counts collateral |
| **Protocol** | [Licredity](https://licredity.com) v1/v2 — position collateral accounting |
| **Vulnerable code** | `Position::removeFungible` swap-and-pop assembly (missing moved-element index fix-up) |
| **Bug class** | Stale cached index after swap-and-pop |
| **Finding** | Cyfrin — Licredity v2.0, 2025-09 · #62348 · reporter **Immeas** |
| **Report** | [2025-09-01-cyfrin-licredity-v2.0.md](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl.md) |
| **Status** | Audit finding — fixed in PR#64. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `Position` tracks fungibles in an array **and** a `fungibleStates` mapping (1-based index + balance).
2. On full remove, the code swap-and-pops the array but **never** updates the moved tail element's cached index.
3. Remove A from `[A,B,C]` → array becomes `[C,B]` but `index(C)` stays 3.
4. Remove C with stale index=3 while len=2 → B is written past the array end and popped from the live range.
5. **HARM:** B has a ghost mapping balance of 1 ether but is missing from `fungibles[]`; appraisal under-counts.

---

## The vulnerable code

```solidity
// remove a fungible from the fungibles array
assembly ("memory-safe") {
    let slot := add(self.slot, FUNGIBLES_OFFSET)
    let len := sload(slot)
    mstore(0x00, slot)
    let dataSlot := keccak256(0x00, 0x20)

    if iszero(eq(index, len)) {
        sstore(add(dataSlot, sub(index, 1)), sload(add(dataSlot, sub(len, 1))))
    }

    sstore(add(dataSlot, sub(len, 1)), 0)
    sstore(slot, sub(len, 1)) // @> VULN: no fungibleStates[moved].index = index
}
```

**Fix:** after the swap, set `fungibleStates[moved].index = index` (1-based).

---

## Root cause

Two structures must stay in sync. The array move is performed; the mapping index is not. Later removals trust the stale index and corrupt neighboring slots.

## Preconditions

- A position holds ≥2 fungibles.
- A non-tail asset is fully removed (triggers swap-and-pop).
- A subsequent remove uses the moved asset's stale index.

## Attack walkthrough

1. Deposit A, B, C → indexes 1, 2, 3.
2. Fully remove A → C moves to slot 0; `index(C)` stays 3.
3. Fully remove C → assembly uses index=3, len=2; B vanishes from the array.
4. `fungibleBalance(B) == 1 ether` but B ∉ `fungibles[]`; `appraise()` under-counts.

## Diagrams

```mermaid
flowchart TD
  A["fungibles = [A, B, C]<br/>idx A=1 B=2 C=3"] --> B["remove A fully"]
  B --> C["array = [C, B]<br/>idx C still 3 STALE"]
  C --> D["remove C with idx=3, len=2"]
  D --> E["B written past end + popped"]
  E --> F["B ghost in mapping<br/>appraisal under-counts"]
```

## Impact

- Inconsistent `fungibles[]` vs `fungibleStates`.
- Removing X can drop Y from the array.
- Valuation/health that iterates the array under- or over-counts positions.

## Fix

**Rewrite the moved fungible's index when swap-and-pop removes an asset.** When a full
withdrawal moves the last fungible into the removed slot, `withdraw()` now also writes that
slot's 1-based index into the moved asset's `fungibleStates` word and keeps its balance. Only
that assembly block (and two comments) change; the storage layout and the external interface
are unchanged. This
is the fix Licredity shipped ([PR#64](https://github.com/Licredity/licredity-v1-core/pull/64),
commit [`ad095fc`](https://github.com/Licredity/licredity-v1-core/commit/ad095fc6d2de3f61f6c48ddfe60b98eff410f50d)).

```diff
                 if iszero(eq(index, len)) {
-                    // overwrite removed slot with the last element (swap)
-                    sstore(add(dataSlot, sub(index, 1)), sload(add(dataSlot, sub(len, 1))))
-                }
+                    // overwrite removed fungible's slot with the last fungible
+                    let lastFungible := sload(add(dataSlot, sub(len, 1)))
+                    sstore(add(dataSlot, sub(index, 1)), lastFungible)
 
-                // pop — shrinks length but never rewrites fungibleStates[moved].index
+                    // update moved fungible's state (index in the high 128 bits, balance kept)
+                    mstore(0x00, lastFungible)
+                    mstore(0x20, add(self.slot, FUNGIBLE_STATES_OFFSET))
+                    let stateSlot := keccak256(0x00, 0x40)
+                    sstore(
+                        stateSlot, or(shl(128, index), and(sload(stateSlot), 0xffffffffffffffffffffffffffffffff))
+                    )
+                }
+
+                // pop
                 sstore(add(dataSlot, sub(len, 1)), 0)
-                sstore(slot, sub(len, 1)) // @> VULN: swap-and-pop without updating the moved element's cached index
-                // FIX: after the swap, set fungibleStates[moved].index = index (1-based)
+                sstore(slot, sub(len, 1))
```

**Why it stops the exploit.** The attack depends on `index(C)` still being 3 after A is
removed and C has moved to slot 0. With the fix, removing A sets `index(C)` to 1, so the
exploit's own check `require(index(C) == 3, "after A: C index stale")` reverts and the whole
`run()` is rolled back. Done by hand on the patched code, the same two removals (A, then C)
leave `fungibles = [B]` with `index(B) = 1`, B's 1-ether balance intact, and `appraise()`
returning 1 ether, so B is never ghosted.

**Provenance.** Cyfrin recommended setting `fungibleStates[moved].index = index` after the
swap; Licredity shipped exactly that in assembly. The patch copies the shipped assembly. The
one adjustment is the bit position: this reduction packs the state as `(index << 128) | balance`,
so the index is shifted by 128 (not the real `FungibleState`'s 192) and the low 128 balance bits
are kept. The other changed lines are comments that described the missing fix-up.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl.sol](patch/src/test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl.sol);
[test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl_patch.sol](test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_removeFungible_missingIndexFixup_corruptsArray` (control, original code) | PASS: B keeps a 1-ether mapping balance but is missing from `fungibles[]`; `appraise()` is below 1 ether |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `after A: C index stale`; the same removals by hand leave B enumerated at index 1 and `appraise()` = 1 ether |
| `test_patched_depositWithdrawKeepsArrayAndIndexesInSync` (functionality) | PASS: partial and full withdrawals of head and tail, re-deposits; every `fungibles[k]` has index `k + 1`, appraisal matches, all tokens returned |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `PositionManager`. "Go to the fix" stops on the write that gives C
its new index while A is being removed.

## Sources

- [AuditVault finding #62348](https://github.com/Auditware/AuditVault/blob/main/findings/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl.md)
- [Cyfrin Licredity v2.0 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md)
- Vulnerable source: `Licredity/licredity-v1-core@e8ae10a` — `src/types/Position.sol` (`removeFungible`)
- Fix: [PR#64](https://github.com/Licredity/licredity-v1-core/pull/64) commit `ad095fc`

### Taxonomy (AuditVault)

- `severity/high` · `sector/lending` · `sector/dex` · `platform/cyfrin`
- genome: lockup · permanent · fot-slippage · liquidation-underwater · oracle-freshness
