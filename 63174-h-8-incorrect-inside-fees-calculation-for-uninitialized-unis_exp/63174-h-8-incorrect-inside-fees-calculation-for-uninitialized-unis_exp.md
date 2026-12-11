# Ammplify — H-8: Uninitialized Uniswap ticks inflate `getInsideFees` (funds stuck)

> **Vulnerability classes:** fee-calculation · locked-funds · data/uninitialized

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/sherlock` · `fee-calculation` · `locked-funds` · `data/uninitialized`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — position permanently stuck (underflow); also enables fee inflation theft |
| **Protocol** | Ammplify |
| **Vulnerable code** | `PoolLib.getInsideFees` treats uninitialized tick outsides as 0 → inside = global |
| **Finding** | #63174 / issue 422 · panprog |
| **Status** | Fixed PR #32 |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Open maker while ticks uninitialized and price inside range.
2. Snapshot stores `feeGrowthInside = feeGrowthGlobal` (inflated).
3. Settle initializes ticks; later `getInsideFees` returns ~0.
4. `compound` does `new - stored` → underflow; funds stuck forever.

---

## The vulnerable code

```solidity
feeGrowthInside0X128 = feeGrowthGlobal0X128 - lowerFeeGrowthOutside0X128 - upperFeeGrowthOutside0X128;
// @> VULN: uninitialized outside=0 → inside = global
// FIX: if tick not initialized, return 0
```

## Diagrams

```mermaid
flowchart TD
    A["Open on uninit ticks"] --> B["Snapshot inside = feeGrowthGlobal"]
    B --> C["Mint initializes ticks"]
    C --> D["Later getInsideFees ~ 0"]
    D --> E["0 - global underflows"]
    E --> F["Position permanently stuck"]
```

## Fix

**Read an uninitialized Uniswap tick as Uniswap would initialize it.** `getInsideFees` now reads
each tick's `initialized` flag. An uninitialized tick at or below the current tick gets
`feeGrowthOutside = feeGrowthGlobal` (the value Uniswap's `Tick.update` writes when the tick is
initialized); one above the current tick keeps 0. The globals are read once at the top instead
of only in the in-range branch. Nothing else changes: same storage, same interface. This is the
change Ammplify shipped for this issue
([AmmplifyPublic commit 2d0d9da](https://github.com/itos-finance/AmmplifyPublic/commit/2d0d9daebea43bd0ae78671317654507f9ca4418)).

```diff
-        (, , uint256 lowerFeeGrowthOutside0X128, uint256 lowerFeeGrowthOutside1X128) = _readTick(poolContract, lowerTick);
-        (, , uint256 upperFeeGrowthOutside0X128, uint256 upperFeeGrowthOutside1X128) = _readTick(poolContract, upperTick);
+        (bool lowerInit, , uint256 lowerFeeGrowthOutside0X128, uint256 lowerFeeGrowthOutside1X128) = _readTick(poolContract, lowerTick);
+        (bool upperInit, , uint256 upperFeeGrowthOutside0X128, uint256 upperFeeGrowthOutside1X128) = _readTick(poolContract, upperTick);
         int24 cur = poolContract.currentTick();
+        uint256 feeGrowthGlobal0X128 = poolContract.feeGrowthGlobal0X128();
+        uint256 feeGrowthGlobal1X128 = poolContract.feeGrowthGlobal1X128();
+        // FIX: an uninitialized tick reads as 0. Use the value Uniswap would give it on initialization:
+        // feeGrowthGlobal if the tick is at or below the current tick, else 0.
+        if (!lowerInit && cur >= lowerTick) {
+            lowerFeeGrowthOutside0X128 = feeGrowthGlobal0X128;
+            lowerFeeGrowthOutside1X128 = feeGrowthGlobal1X128;
+        }
+        if (!upperInit && cur >= upperTick) {
+            upperFeeGrowthOutside0X128 = feeGrowthGlobal0X128;
+            upperFeeGrowthOutside1X128 = feeGrowthGlobal1X128;
+        }
         if (cur < lowerTick) {
             feeGrowthInside0X128 = lowerFeeGrowthOutside0X128 - upperFeeGrowthOutside0X128;
             feeGrowthInside1X128 = lowerFeeGrowthOutside1X128 - upperFeeGrowthOutside1X128;
@@
         } else {
-            uint256 feeGrowthGlobal0X128 = poolContract.feeGrowthGlobal0X128();
-            uint256 feeGrowthGlobal1X128 = poolContract.feeGrowthGlobal1X128();
-            // FIX: if either tick uninitialized, return 0
-            feeGrowthInside0X128 = feeGrowthGlobal0X128 - lowerFeeGrowthOutside0X128 - upperFeeGrowthOutside0X128; // @> VULN: uninitialized ticks return outside=0 → inside = feeGrowthGlobal (inflated)
+            feeGrowthInside0X128 = feeGrowthGlobal0X128 - lowerFeeGrowthOutside0X128 - upperFeeGrowthOutside0X128; // FIX: empty range → global - global - 0 = 0
             feeGrowthInside1X128 = feeGrowthGlobal1X128 - lowerFeeGrowthOutside1X128 - upperFeeGrowthOutside1X128;
         }
```

**Why it stops the exploit.** The position is opened on the 720-960 range at tick 840 while
neither tick is initialized and `feeGrowthGlobal` is 1e30. The vulnerable code computed
1e30 - 0 - 0 = 1e30 and stored it as the position's checkpoint; once the ticks were initialized
the real inside growth was 0, and `compound`'s `0 - 1e30` reverted forever. With the fix the lower
tick reads as 1e30 and the upper as 0, so the checkpoint is 1e30 - 1e30 - 0 = 0. The PoC's
`require(inflatedSnapshot == 1e30)` reverts with `inflated to feeGrowthGlobal`; replaying the
same steps on the patched walker, `compound` after the ticks are initialized computes 0 - 0 and
succeeds, so the position is not stuck. The same rule gives an uninitialized range 0 inside
growth wherever the price is (the functionality test checks below, inside and above it), which
also removes the inflated fees that the finding's theft path collects.

**Provenance.** Sherlock issue 422 records the fix as itos-finance/Ammplify PR #32 (a private
repo). The same change is public as commit 2d0d9da in itos-finance/AmmplifyPublic ("handle
uninitialized ticks correctly", on the `422-UninitTicksAndNoFullBorrow` branch). The patch applies
its `getInsideFees` change; the protocol passes `currentTick` and the globals in as arguments,
here they are read from the mock pool at the top of the function. The same commit's other change
(one extra unit of liquidity on a node's first settle) is not part of this bug and is not
modelled. The auditor's suggestion, quoted in the `FIX:` comment of the vulnerable code above
("return 0 when either tick is uninitialized", plus resetting node fees with a "base inside fees"
term), is not what Ammplify shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis.sol](patch/src/test/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis.sol);
[test/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis_patch.sol](test/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflatedInsideFeesStucksPosition` (control, original code) | PASS: snapshot 1e30 (= `feeGrowthGlobal`), `compound` reverts with `underflow feeDiffInside`, position stuck |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated to feeGrowthGlobal`; snapshot 0, and `compound` after tick initialization succeeds |
| `test_patched_emptyRangeAccruesFees` (functionality) | PASS: position opened on an empty range, ticks minted, 7e18 / 3e18 of growth in range is read as inside growth |
| `test_patched_insideFeesMatchUniswap` (functionality) | PASS: initialized ticks give the standard values below (20e18), inside (60e18) and above (20e18) the range; an uninitialized range gives 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops where the uninitialized lower tick is
read as `feeGrowthGlobal`.

## Sources

- [AuditVault #63174](https://github.com/Auditware/AuditVault/blob/main/findings/63174-h-8-incorrect-inside-fees-calculation-for-uninitialized-unis.md)
- [Sherlock #422](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/422)
- Source: `src/Pool.sol` getInsideFees (fix PR #32)
