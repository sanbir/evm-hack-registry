# Roots — [H-01] Overwriting collateral breaks collateral gains logic

> **Vulnerability classes:** integer-bounds · underflow · fix-arithmetic · known-pattern

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/55111-…_exp.sol](test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/cdp` · `severity/high` · genome: `integer-bounds` · `underflow` · `fix-arithmetic`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — reusing a sunset collateral index pays old gains in the new token; other depositors cannot claim |
| **Protocol** | Roots — `StabilityPool` collateral enable / gains |
| **Vulnerable code** | Overwrite clears `epochToScaleToSums` but not `collateralGainsByDepositor` / `depositSums` |
| **Bug class** | Incomplete state wipe on index reuse |
| **Finding** | Pashov Audit Group — Roots security review 2025-02-09 · #55111 |
| **Report** | [Roots-security-review_2025-02-09.md](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa.md) |
| **Fix** | Do not overwrite sunset collaterals; add disable-after-expiry without reusing dirty indices |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Alice accrues coll-A gains on stability-pool index 0 and leaves them unclaimed.
2. Coll A is sunset; coll C is enabled and **reuses index 0**.
3. Product sums for index 0 are zeroed; Alice's pending gain mapping is **not**.
4. Alice claims index 0 and is paid in coll-C tokens for her coll-A leftover, draining the pool.
5. Bob's coll-C claim reverts (`transfer amount exceeds balance`).

## Vulnerable code

```solidity
function _overwriteCollateral(uint256 index, MockCollateral coll) internal {
    collateralTokens[index] = coll;
    sunsetExpiry[index] = 0;
    epochToScaleToSums[index][0][0] = 0; // @> VULN: only product sums cleared
    // depositSums[*][index] and collateralGainsByDepositor[*][index] left dirty
}
```

**Fix:** never reuse sunset indices, or wipe all per-depositor gain state for the index before reuse.

## Diagrams

```mermaid
sequenceDiagram
  participant Alice
  participant Bob
  participant SP as StabilityPool
  participant CA as CollA
  participant CC as CollC
  Alice->>SP: provide + accrue collA gains 50
  Note over SP: index0 gains Alice=50
  SP->>SP: sunset collA then enable collC at index0
  SP->>SP: clear product sums only
  SP->>CC: mint 50 into pool
  Alice->>SP: claimCollateralGains index0
  SP->>Alice: transfer 50 collC via leftover collA gain
  Bob->>SP: claim collC
  SP-->>Bob: revert empty pool
```

## Impact

Depositors of a new collateral can have their gains drained by leftover accounting from a previous collateral on the same index; claims may also DoS via underflow on `sums - depSums`.

## Sources

- [AuditVault #55111](https://github.com/Auditware/AuditVault/blob/main/findings/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa.md)
- [Pashov Roots 2025-02-09](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md)
- Reduced StabilityPool overwrite path from the finding (sunset expiry reduced to immediate for offline PoC)

## Fix

**Give each collateral its own index and retire sunset slots in place.** `enableCollateral` always appends a new index. `disableAfterExpiry` retires a sunset collateral after expiry by setting an appended `collateralDisabled` flag. The token slot, `epochToScaleToSums`, `depositSums`, and `collateralGainsByDepositor` stay as they are. Existing function signatures are unchanged.

```diff
     uint256 public totalDeposits;
+    // Retired by disableAfterExpiry. Appended so existing slots stay put.
+    mapping(uint256 => bool) public collateralDisabled;

     function enableCollateral(MockCollateral coll) external returns (uint256 index) {
-        // Prefer overwriting a sunset-expired slot (the buggy path).
-        for (uint256 i = 0; i < collateralCount; i++) {
-            if (sunsetExpiry[i] != 0 && sunsetExpiry[i] <= block.timestamp) {
-                index = i;
-                _overwriteCollateral(index, coll);
-                return index;
-            }
-        }
+        // Never reuse a sunset index. Pending gains stay on the collateral that
+        // accrued them; retire that collateral with disableAfterExpiry.
         index = collateralCount;
         collateralTokens[index] = coll;
         sunsetExpiry[index] = 0;
         collateralCount += 1;
     }

-    /// @dev Bug: clears product sums but NOT per-depositor gain state.
-    function _overwriteCollateral(uint256 index, MockCollateral coll) internal {
-        collateralTokens[index] = coll;
-        sunsetExpiry[index] = 0;
-        // Clear product sums for the reused index…
-        epochToScaleToSums[index][0][0] = 0; // @> VULN: only product sums cleared
-        // FIX: also clear depositSums[*][index] and collateralGainsByDepositor[*][index]
-        // (or never reuse the index). Per-user maps are intentionally NOT wiped here.
+    /// @dev Retire a sunset collateral after expiry. The index is not reassigned
+    ///      and collateralGainsByDepositor / depositSums are left intact.
+    function disableAfterExpiry(uint256 index) external {
+        require(index < collateralCount, "index");
+        require(sunsetExpiry[index] != 0 && sunsetExpiry[index] <= block.timestamp, "not expired");
+        require(!collateralDisabled[index], "already disabled");
+        collateralDisabled[index] = true;
     }

     function offsetAndDistribute(uint256 index, uint256 collGain) external {
+        require(!collateralDisabled[index], "collateral disabled");
         MockCollateral coll = collateralTokens[index];
```

**Why it stops the exploit.** `run()` enables coll C and requires the returned index to be 0. The patched call stores coll C at index 1, so `require(idx == 0)` reverts with `should overwrite index 0`. That rolls the call back: Alice's coll C balance stays 0, index 0 stays coll A, and the pool is not drained. Playground profit on the patched run is 0.

**Provenance.** This is the mitigation in the [Pashov Roots review, H-01](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md): do not overwrite sunset collaterals, and add a function that disables them after expiry. The report names fixes-review commit `ce3f41d9` on `roots-fi/roots-core`; that repository is not public, so the patch follows the written recommendation. `offsetAndDistribute` rejects a disabled index so retirement blocks a new distribution, while a claim of gains already accrued still pays that index's token. The reduced PoC has no owner, so `disableAfterExpiry` is permissionless, as `enableCollateral` and `startCollateralSunset` already are.

**Verified with Foundry.** The patched copy is [patch/src/test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa.sol](patch/src/test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa.sol). [test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa_patch.sol](test/55111-h-01-overwriting-collateral-breaks-collateral-gains-logic-pa_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Alice's coll C balance is 50e18 and Bob's claim fails |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `should overwrite index 0`; index 0 stays coll A and Alice's coll C balance stays 0 |
| `test_patched_freshIndexPaysOldToken` (functionality) | PASS: coll C is index 1; Alice and Bob each receive 50e18 coll A and 25e18 coll C |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on `index = collateralCount` in `enableCollateral`, where coll C is stored at index 1.
