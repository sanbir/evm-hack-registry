# Ammplify — H-3: Pool liquidity vs node liquidity mismatch from wrong `PoolWalker.settle` route

> **Vulnerability classes:** vuln/logic/fee-calculation · wrong-state · fee-accounting

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid_exp.sol](test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/sherlock` · `fee-calculation` · `wrong-state` · `variant` · `fee-accounting` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — node accounting diverges from actual pool positions; maker/taker ops on affected ranges revert |
| **Protocol** | Ammplify (itos-finance) |
| **Vulnerable code** | `PoolWalker.settle` uses `treeTick(highTick)` instead of `treeTick(highTick) - 1` |
| **Bug class** | Off-by-one tree index → wrong settlement route |
| **Finding** | Sherlock 2025-09-ammplify · #63169 / issue 208 · reporter **panprog** (+ many) |
| **Report** | [sherlock-audit/2025-09-ammplify-judging](https://github.com/sherlock-audit/2025-09-ammplify-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid.md) |
| **Status** | Audit finding — fixed in itos-finance/Ammplify PR #14. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `WalkerLib.modify` marks nodes using high index `treeTick(highTick) - 1`.
2. `PoolWalker.settle` walks high index `treeTick(highTick)` (one higher).
3. Settlement skips the correct right node → pool never mints that range’s position while node net records liquidity.
4. Later maker/taker/remove on the affected range fail because the pool position is missing.

---

## The vulnerable code

```solidity
function settle(PoolInfo memory pInfo, int24 lowTick, int24 highTick, Data memory data) internal {
    uint24 low = pInfo.treeTick(lowTick);
    uint24 high = pInfo.treeTick(highTick); // @> VULN: missing -1 vs WalkerLib.modify
    // FIX: uint24 high = pInfo.treeTick(highTick) - 1;
    Route memory route = RouteImpl.make(pInfo.treeWidth, low, high);
    // ...
}
```

---

## Root cause

Asymmetric exclusive-high indexing between modify and settle. Routes diverge on the right key, so settlement can miss the dirty right leaf that modify updated.

## Preconditions

- Maker position whose `highTick` maps to a tree index where `treeTick(high)` and `treeTick(high)-1` select different right keys (common on non-aligned ranges).

## Attack walkthrough

1. Maker creates asset on `[-150, 150]` with spacing 10.
2. `WalkerLib.modify` dirties right key `treeTick(150)-1`.
3. `PoolWalker.settle` settles right key `treeTick(150)` instead — correct right never minted.
4. `node.net == LIQ` but `pool.getLiq(rightRange) == 0`.
5. Subsequent `newMaker` / `newTaker` / `removeMaker` on the affected node reverts.

## Diagrams

```mermaid
flowchart TD
    A["WalkerLib.modify high = treeTick-1"] --> B["Right node dirty + net = LIQ"]
    C["PoolWalker.settle high = treeTick"] --> D["Settles wrong right key"]
    B --> E["Node accounting has LIQ"]
    D --> F["Pool position missing"]
    E --> G["Mismatch"]
    F --> G
    G --> H["Further ops on range revert"]
```

## Impact

Inconsistent fee/liquidity accounting; residual balances in facets; failed maker/taker/remove operations for ranges touching the mismatched node. Critical for any protocol path that trusts node state to match the underlying pool.

## Fix

**Settle the same right leaf that modify marks: `treeTick(highTick) - 1`.** The settle walk
(`PoolWalker.settle`, inlined in the PoC as `WalkerHost._settle`) now indexes the exclusive
`highTick` as `treeTick(highTick) - 1`, the leaf `WalkerLib.modify` marks dirty. Only that line
and the comments around it change; storage layout and interface are unchanged. This is the fix
Ammplify shipped ([AmmplifyPublic commit 5298c90](https://github.com/itos-finance/AmmplifyPublic/commit/5298c902c523c3e22eac8ccc37bb4f3ddad37221)).

```diff
-    /// @notice Inlined PoolWalker.settle — WRONG high index (off-by-one vs WalkerLib.modify)
+    /// @notice Inlined PoolWalker.settle — same high index as WalkerLib.modify
     function _settle(PoolInfo memory pInfo, int24 lowTick, int24 highTick) private {
         uint24 low = PoolLib.treeTick(pInfo, lowTick);
-        // FIX: uint24 high = PoolLib.treeTick(pInfo, highTick) - 1;
-        uint24 high = PoolLib.treeTick(pInfo, highTick); // @> VULN: high uses treeTick(highTick) without -1 — different route than WalkerLib.modify; skips correct right node
+        // highTick is exclusive: its last leaf is treeTick(highTick) - 1, as in WalkerLib.modify.
+        uint24 high = PoolLib.treeTick(pInfo, highTick) - 1; // FIX: walk the same route modify marked dirty
         Route memory route = RouteImpl.make(pInfo.treeWidth, low, high);
 
-        // Settle dirty nodes on THIS (wrong) route into the actual pool.
+        // Settle dirty nodes on the route modify marked into the actual pool.
         _settleNode(pInfo, route.leftBase);
         _settleNode(pInfo, route.rightBase);
     }
```

**Why it stops the exploit.** For the maker on `[-150, 150)`, `modify` marks the left leaf 17 and
the right leaf 46 (ticks `[140, 150)`) with net `1e18`. The vulnerable settle walked leaf 47
(`[150, 160)`), which nothing had marked, so leaf 46 was never minted into the pool. With the
fix settle walks leaf 46 and mints `1e18` on `[140, 150)`: node and pool agree. The PoC's
`require(poolLiqRight != nodeLiqRight)` then reverts with `mismatch: pool != node`, and a later
maker, taker or removal on that range finds the position it expects.

**Provenance.** Sherlock records the fix as itos-finance/Ammplify PR #14 (a private repository).
The public mirror carries it as [commit 1749b64](https://github.com/itos-finance/AmmplifyPublic/commit/1749b648a451d6c8ca5d13f1be994c31340a3a77)
(`RouteImpl.make(pInfo.treeWidth, low, high - 1)`), restyled in commit 5298c90 to
`uint24 high = pInfo.treeTick(highTick) - 1;`, which is also the audit's recommended mitigation.
The patch applies that line to the PoC's settle.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid.sol](patch/src/test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid.sol);
[test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid_patch.sol](test/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_wrongSettleRouteMismatchesLiquidity` (control, original code) | PASS: right node net `1e18`, pool liquidity on `[140, 150)` 0, the follow-up op fails |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `mismatch: pool != node`; settled again, the pool holds `1e18` on `[140, 150)` and nothing on `[150, 160)` |
| `test_patched_settleMatchesNodeAccounting` (functionality) | PASS: two makers on disjoint ranges; left and right pool positions equal the node net (`1e18`, `2e18`), no node left dirty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed settle. "Go to the fix" stops on the corrected `high` index.

## Sources

- [AuditVault finding #63169](https://github.com/Auditware/AuditVault/blob/main/findings/63169-h-3-mismatch-in-actual-pools-liquidity-and-pool-nodes-liquid.md)
- [Sherlock 2025-09-ammplify judging #208](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/208)
- Reduced source: sherlock-audit/2025-09-ammplify — `WalkerLib.modify` / `PoolWalker.settle` (fix: itos-finance/Ammplify PR #14)
