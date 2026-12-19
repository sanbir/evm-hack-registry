# ParaSpace — [H-01] Data corruption in NFTFloorOracle; Denial of Service

> **Vulnerability classes:** missing index update · data-corruption · DoS

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/lending` · genome: `missing-modifier` · `data-corruption/price-manipulation` · `dos-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — swap+pop without map fixup makes further feeder removals OOB-revert |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `NFTFloorOracle._removeFeeder` — no index update after swap |
| **Bug class** | Incomplete swap-and-pop bookkeeping |
| **Finding** | Code4rena 2022-11-paraspace · #25723 (H-01) · reporter **csanuragjain** |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Remove feeder B (middle): last feeder C is swapped into B's slot.
2. `feederPositionMap[C].index` still says 2 while array length is 2.
3. `removeFeeder(C)` reads `feeders[2]` → out of bounds revert; C stuck forever.

---

## The vulnerable code

```solidity
feeders[feederIndex] = feeders[feeders.length - 1]; // @> VULN: no map update for moved feeder
// FIX: feederPositionMap[feeders[feederIndex]].index = feederIndex;
feeders.pop();
```

---

## Diagrams

```mermaid
flowchart TD
    A["Feeders A B C at 0 1 2"] --> B["removeFeeder B"]
    B --> C["Array becomes A C"]
    C --> D["Map still says C at 2"]
    D --> E["removeFeeder C OOB reverts"]
    E --> F["Dead feeder cannot be cleared"]
```

---

## Impact

Malfunctioning/malicious feeders cannot be removed after any middle-index removal; oracle integrity breaks over normal operations.

## Remediation

After swap, set `feederPositionMap[feeders[feederIndex]].index = feederIndex` before `pop`.

## Fix

**Record the moved feeder's index during swap-and-pop.** `_removeFeeder` now requires the stored index to point at that feeder. When the feeder is not the last one, the last feeder is copied into the opened slot and `feederPositionMap[lastFeeder].index` is set to that slot before `pop`. Storage layout and the external interface are unchanged.

```diff
     function _removeFeeder(address _feeder) internal {
         require(feederPositionMap[_feeder].registered, "not exist");
         uint8 feederIndex = feederPositionMap[_feeder].index;
-        if (feederIndex >= 0 && feeders[feederIndex] == _feeder) {
-            feeders[feederIndex] = feeders[feeders.length - 1]; // @> VULN: swap without updating moved feeder's index in map
-            // FIX: feederPositionMap[feeders[feederIndex]].index = feederIndex;
-            feeders.pop();
+        require(feeders[feederIndex] == _feeder, "NFTOracle: feeder mismatched");
+        address lastFeeder = feeders[feeders.length - 1];
+        if (_feeder != lastFeeder) {
+            feeders[feederIndex] = lastFeeder;
+            feederPositionMap[lastFeeder].index = feederIndex;
         }
+        feeders.pop();
         delete feederPositionMap[_feeder];
     }
```

**Why it stops the exploit.** The attack removes feeder B, which moves C from index 2 into B's slot, then requires `indexOf(C) == 2`. The index write stores 1, so `run()` reverts with `C map not updated` and the transaction rolls back: the feeder list stays empty and C is not left registered. The call that used to read `feeders[2]` is never reached. An honest removal of B, then of the moved C, leaves A alone at index 0 with C unregistered.

**Provenance.** This is the `_removeFeeder` body ParaSpace shipped in [paraspace-core 780ff794](https://github.com/parallel-finance/paraspace-core/commit/780ff7944f04fa55a6bb4e01ef2ffbb10f805983) (`fix: nftOracle remove feeder invalid access`). That commit also gates `removeFeeder` with `onlyRole(DEFAULT_ADMIN_ROLE)` and adds `removeFeeders`. Those are not in this patch: the reduction has no `AccessControl`, and an owner check would not block this model because the exploit deploys the oracle. The Code4rena recommendation was the one-line index assignment inside the old `if`; the patch uses the shipped body, which also reverts with `NFTOracle: feeder mismatched` when the stored index points at a different in-range feeder. Sponsor yubo-ruan confirmed the finding.

**Verified with Foundry.** The patched copy is
[patch/src/test/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod.sol](patch/src/test/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod.sol);
[test/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod_patch.sol](test/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod_patch.sol)
runs the same `Exploit` against it. The control is the existing `test_exploit`.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: three feeders at indices 0, 1, 2; after removing B, C stays mapped at 2, removing C reverts, the count stays 2, and C stays registered |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `C map not updated`; feeder count 0, A, B, and C unregistered |
| `test_patched_removalsKeepFeederIndices` (functionality) | PASS: removing B moves C to index 1; removing C succeeds and leaves A at index 0; removing the first of a new pair writes the survivor to index 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the index write that sets the moved feeder to slot 1.

## Sources

- [AuditVault #25723](https://github.com/Auditware/AuditVault/blob/main/findings/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod.md)
- [Code4rena 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/misc/NFTFloorOracle.sol`
