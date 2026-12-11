# Megapot — Unoptimized subset matches counting exceeds Base tx gas limit

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64141-h-02-unoptimized-subset-matches-counting-implementation-will.md -->
<!-- date: 2025-11 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/gaming · genome: gas-limit · permanent

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — entropy callback exceeds Base 25M tx gas → drawing never settles |
| **Protocol** | Megapot |
| **Bug class** | Uncached `generateSubsets` inside `bonusballMax × normalTiers` nested loops |
| **Finding** | Code4rena 2025-11-megapot H-02 · #64141 |
| **Report** | https://code4rena.com/reports/2025-11-megapot |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64141-h-02-unoptimized-subset-matches-counting-implementation-will.md) |
| **Status** | Audit finding — sample+extrapolate gas PoC |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`_countSubsetMatches` regenerates subsets for every bonusball. At `bonusballMax=129` the settlement callback measures ~25.8M gas and exceeds Base's 25M per-tx limit, so Pyth cannot settle the drawing.

**HARM:** extrapolated settlement gas at real `bonusballMax` exceeds Base tx gas limit → permanent drawing DoS.

---

## Root cause

Uncached combinatorial subset generation inside nested settlement loops.

## Preconditions

Large pool → high `bonusballMax` (e.g. 129 at 16M USDC cap).

## Attack walkthrough

Sample gas at small `bonusballMax`, extrapolate linearly to 129, require `> 25_000_000`.

## Diagrams

```mermaid
flowchart TD
    A["scaledEntropyCallback"] --> B["_countSubsetMatches"]
    B --> C["for i in 1..bonusballMax"]
    C --> D["for k in 1..normalTiers"]
    D --> E["generateSubsets uncached"]
    E --> F{"gas > 25M Base limit?"}
    F -->|Yes| G["callback fails - drawing stuck"]
```

## Impact

Drawings at high `bonusballMax` cannot be settled; jackpot liveness fails.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64141-h-02-unoptimized-subset-matches-counting-implementation-will.md)
- Report: https://code4rena.com/reports/2025-11-megapot
- Reduced source provenance: github.com/code-423n4/2025-11-megapot@f0a7297 TicketComboTracker.sol

## Fix

**Generate the winning-ball subsets once per tier, outside the bonusball loop.** `_countSubsetMatches`
now builds `subsetsArr` with one `generateSubsets` call per tier before the bonusball loop, and every
(bonusball, tier) pair reads from it. The match arithmetic, the storage layout and the external
interface are unchanged.

```diff
         matches = new uint256[]((_tracker.normalTiers + 1) * 2);
         dupMatches = new uint256[]((_tracker.normalTiers + 1) * 2);
 
-        for (uint8 i = 1; i <= _tracker.bonusballMax; i++) { // @> VULN: regenerates subsets for every bonusball (1..bonusballMax)
-            for (uint8 k = 1; k <= _tracker.normalTiers; k++) { // @> VULN: nested over all normal tiers
-                uint256[] memory subsets = Combinations.generateSubsets(_normalBallsBitVector, k); // @> VULN: uncached generateSubsets
-                // FIX: cache subsetsArr[k-1] outside the bonusball loop
+        // FIX: generate the subsets once per tier, before the bonusball loop (they do not depend on i)
+        uint256[][] memory subsetsArr = new uint256[][](_tracker.normalTiers);
+        for (uint8 k = 1; k <= _tracker.normalTiers; k++) {
+            subsetsArr[k - 1] = Combinations.generateSubsets(_normalBallsBitVector, k);
+        }
+        for (uint8 i = 1; i <= _tracker.bonusballMax; i++) {
+            for (uint8 k = 1; k <= _tracker.normalTiers; k++) {
+                uint256[] memory subsets = subsetsArr[k - 1]; // FIX: reuse the cached subsets
                 for (uint256 l = 0; l < subsets.length; l++) {
                     if (i == _bonusball) {
                         matches[(k * 2) + 1] += _tracker.comboCounts[i][subsets[l]].count;
```

**Why it stops the exploit.** The subsets of the winning normal balls depend only on the bitvector
and the tier, so regenerating them for every bonusball was pure repeated work: 5 × `bonusballMax`
calls instead of 5. With the cache the only per-bonusball cost left is the `comboCounts` lookups.
In the Foundry run the 8-bonusball sample drops from 2,265,411 to 1,339,862 gas, the PoC's linear
extrapolation to `bonusballMax = 129` drops from 36,529,704 to 21,605,178 gas, and a settlement
measured directly at `bonusballMax = 129` costs 19,295,415 gas. All are under Base's 25M per-transaction
limit, so the PoC's own harm check reverts with `DoS not demonstrated: under Base gas limit`.

**Provenance.** This is recommended mitigation 1 of the finding (cache the subsets), applied as the
finding's diff gives it ([Code4rena report](https://code4rena.com/reports/2025-11-megapot)). The
report shows no sponsor response, fix PR or mitigation review for H-02, so no shipped Megapot fix
was found to adopt. The finding's second option, a hard cap on `bonusballMax`, was not used: it
limits pool size instead of removing the redundant work. The finding itself measured the full
Megapot callback at 25,834,562 gas before and 15,769,995 gas after this change. The numbers above
come from this PoC's reduced `Combinations` model, not from the real contract.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64141-h-02-unoptimized-subset-matches-counting-implementation-will.sol](patch/src/test/64141-h-02-unoptimized-subset-matches-counting-implementation-will.sol);
[test/64141-h-02-unoptimized-subset-matches-counting-implementation-will_patch.sol](test/64141-h-02-unoptimized-subset-matches-counting-implementation-will_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: sample 2,265,411 gas at `bonusballMax = 8`, extrapolated 36,529,704 > 25M |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DoS not demonstrated: under Base gas limit`; sample 1,339,862 gas, extrapolated 21,605,178, measured at `bonusballMax = 129`: 19,295,415 |
| `test_patched_matchCountsUnchanged` (functionality) | PASS: with tickets on 6 bonusballs, the cached loop returns the same `matches` and `dupMatches` as the original loop for every drawn bonusball |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `generateSubsets` call that now runs
once per tier, before the bonusball loop.
