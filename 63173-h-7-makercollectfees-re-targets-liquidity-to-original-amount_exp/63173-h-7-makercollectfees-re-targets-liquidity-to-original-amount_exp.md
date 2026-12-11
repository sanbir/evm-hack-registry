# Ammplify — H-7: `collectFees` re-targets original `asset.liq` after `adjustMaker`

> **Vulnerability classes:** decimal-mismatch · fee-theft · cross-contract-state-consistency

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/sherlock` · `fee-theft` · `cross-contract-state-consistency`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — position size jumps on fee collection; IL / unexpected exposure |
| **Protocol** | Ammplify |
| **Vulnerable code** | `Maker.collectFees` targets `asset.liq` never updated by `adjustMaker` |
| **Finding** | #63173 / issue 421 · panprog (+ many) |
| **Status** | Fixed in itos-finance/Ammplify PR #31 |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. `newMaker` stores `asset.liq = 300e18`.
2. `adjustMaker` sets live liq to `100e18` but leaves `asset.liq` unchanged.
3. `collectFees` re-targets to `asset.liq` → position snaps back to 300e18.
4. User who expected fee-only collection is re-exposed (or may brick if diamond underfunded).

---

## The vulnerable code

```solidity
// We collect simply by targeting the original liq balance.
uint128 target = a.liq; // @> VULN: original amount; adjustMaker never updated asset.liq
// FIX: a.liq = targetLiq in adjustMaker; collect uses live target
```

## Diagrams

```mermaid
flowchart LR
    A["newMaker liq=300"] --> B["adjustMaker live=100 asset.liq=300"]
    B --> C["collectFees targets asset.liq"]
    C --> D["live jumps 100 to 300"]
    D --> E["Unexpected IL / exposure"]
```

## Fix

**Record the adjusted liquidity as asset.liq in adjustMaker.** After moving the live position to
`targetLiq`, `adjustMaker` also writes `a.liq = targetLiq`. That is the only code change:
`collectFees` still re-targets `asset.liq`, and the storage layout and interface are unchanged
(the other diff lines are comments). This is the fix Ammplify shipped
([commit 3e27c9e](https://github.com/itos-finance/AmmplifyPublic/commit/3e27c9e9c0c5b944e694c4cc97e3ce16774cf985),
merged as PR #31).

```diff
-    /// @notice adjustMaker — changes live liquidity but NOT asset.liq
+    /// @notice adjustMaker — changes live liquidity AND asset.liq
     function adjustMaker(uint256 id, uint128 targetLiq) external {
         Asset storage a = assets[id];
         require(a.owner != address(0), "no asset");
-        // FIX: a.liq = targetLiq;
+        // The new "original" liq collectFees re-targets is now targetLiq.
         a.liveLiq = targetLiq;
-        // asset.liq left at original creation amount
+        a.liq = targetLiq; // FIX: adjustMaker updates asset.liq (Ammplify PR #31)
     }
```

**Why it stops the exploit.** The harm needs `asset.liq` to still hold the creation amount
(300e18) after the owner reduced the position to 100e18, so that `collectFees` snaps the live
liquidity back to 300e18. With the fix `asset.liq` is 100e18 right after the adjust. The run's
check that the stored liq is still the original (`require(storedLiqOf == 300e18)`) reverts with
`stored still original` and the whole run is rolled back. Replaying the same sequence by hand on
the patched facet (create 300e18, reduce to 100e18, fund the diamond with 1e20, collect fees),
the position stays at 100e18, the diamond balance stays at 1e20 and the user is charged nothing.

**Provenance.** Sherlock issue 421 recommends changing `asset.liq` to the target liquidity in
`adjustMaker`. Ammplify did exactly that in commit 3e27c9e ("Make clearer adjustment distinction
and settle to recipient", PR #31 from branch `420/421/492-adjustBalances`) in
itos-finance/AmmplifyPublic, adding `asset.liq = targetLiq;` after the settlement and leaving
`collectFees` as it was. The patch adopts only that line; the rest of the commit (the add/reduce
branch condition and settling reductions to the recipient) addresses other findings and has no
counterpart in this reduction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount.sol](patch/src/test/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount.sol);
[test/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount_patch.sol](test/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_collectFeesRestoresOriginalLiq` (control, original code) | PASS: live liq 100e18 after the adjust, 300e18 after `collectFees` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stored still original`; replayed by hand, live liq stays 100e18 after `collectFees`, diamond keeps 1e20, user pays 0 |
| `test_patched_collectKeepsAdjustedLiquidity` (functionality) | PASS: unadjusted position keeps 300e18; reduced to 50e18 stays 50e18; raised to 500e18 stays 500e18; repeated collects change nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed facet. "Go to the fix" stops on the line in `adjustMaker` that now
records the adjusted liquidity as `asset.liq`.

## Sources

- [AuditVault #63173](https://github.com/Auditware/AuditVault/blob/main/findings/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount.md)
- [Sherlock #421](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/421)
- Source: `src/facets/Maker.sol` collectFees / adjustMaker (fix PR #31)
