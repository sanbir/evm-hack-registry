# Parallel 3.1 — processSurplus always reverts for managed collateral

> **Vulnerability classes:** frozen-funds · permanent · dos-resistance

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral_exp.sol](test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65528-surplusprocesssurplus-always-reverts-for-managed-collateral.md -->
<!-- date: 2026-03 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/governance` · `sector/lending` · `sector/stable` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `impact/dos/permanent` · genome: `frozen-funds` · `permanent` · `dos-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — permanent DoS of surplus capture for all managed collateral |
| **Protocol** | [Parallel Parallelizer](https://github.com/parallel-protocol/parallel-parallelizer) |
| **Vulnerable code** | `Surplus.processSurplus` → `Swapper._swap` transferFrom diamond |
| **Bug class** | Surplus measured on manager; pull from diamond (balance always 0) |
| **Finding** | Cyfrin Parallel 3.1 v2.0, 2026-03-04 · #65528 · 0xStalin |
| **Report** | [Cyfrin report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-03-04-cyfrin-parallel3.1-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65528-surplusprocesssurplus-always-reverts-for-managed-collateral.md) |
| **Status** | Fixed in `2dfad62` |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Managed collateral lives on an external manager/strategy, never on the diamond.
2. `getCollateralSurplus` correctly uses `manager.totalAssets()`.
3. `processSurplus` self-swaps and `transferFrom`s from the diamond.
4. Diamond balance is 0 → transfer reverts for any positive surplus.
5. HARM: strategy yield can never be captured as distributable tokenP.

---

## The vulnerable code

```solidity
IERC20(tokenIn).safeTransferFrom(
    msg.sender, // @> VULN: diamond has 0 managed collateral
    LibManager.transferRecipient(...),
    amountIn
);
```

**Fix:** `LibManager.release` surplus to the diamond before the self-swap.

---

## Root cause

Surplus accounting follows managed total assets, but the swap pull path assumes the diamond holds the tokens — true only for unmanaged collateral.

---

## Preconditions

- Collateral configured as managed (`isManaged`).
- Strategy has yield so surplus > 0.

---

## Attack walkthrough

1. Mint tokenP with managed collateral (tokens go user → manager).
2. Simulate strategy yield on the manager.
3. `getCollateralSurplus` reports positive surplus.
4. `processSurplus` reverts on `transferFrom(diamond, manager, surplus)`.

---

## Diagrams

```mermaid
sequenceDiagram
    participant G as Governor
    participant D as Diamond
    participant M as Manager
    G->>D: processSurplus
    D->>M: totalAssets surplus
    D->>D: swapExactInput self-call
    D->>M: transferFrom diamond amount
    Note over D,M: REVERT diamond bal=0
```

---

## Impact

Permanent DoS on surplus processing for managed assets — the primary surplus source (strategy yield) is uncapturable.

---

## Fix

**Release the managed surplus to the diamond before the self-swap.** For managed collateral,
`processSurplus` now has the manager send the surplus to the diamond before it approves itself and
self-calls `swapExactInput`. That is the only change: the storage layout, the interface and the
swap path in `_swap` are as before. This is the fix Parallel shipped in
[commit 2dfad62](https://github.com/parallel-protocol/parallel-parallelizer/commit/2dfad6252bf84c3b1d66607f8f9969a164bb26ff).

```diff
         uint256 collateralSurplus = getCollateralSurplus();
         require(collateralSurplus > 0, "no surplus");
 
-        // FIX: if (isManaged) manager.release(address(this), collateralSurplus);
+        if (isManaged) manager.release(address(this), collateralSurplus); // FIX: bring the surplus to the diamond first
 
         collateral.approve(address(this), collateralSurplus);
         // self-call: msg.sender inside _swap is the diamond
```

**Why it stops the exploit.** The harm is that the self-swap pulls the surplus from the diamond
(`transferFrom(msg.sender = diamond, manager, amountIn)`) while managed collateral only ever sits
on the manager, so the diamond's balance is 0 and every `processSurplus` reverts. With the fix the
manager first releases the 8e6 surplus to the diamond; the `transferFrom` then has the balance it
needs, sends the 8e6 back to the manager and `processSurplus` returns 8e6. The PoC's `run()` requires
`processSurplus` to have reverted, so on the patched code it reverts with
`processSurplus should revert for managed collat` and is rolled back. Replaying the same state
(100e6 minted into the manager, 8e6 yield), `processSurplus(0)` processes all 8e6, the diamond ends
with 0 and the manager with its full 108e6.

**Provenance.** Parallel's commit 2dfad62 adds
`if (collatInfo.isManaged > 0) LibManager.release(collateral, address(this), collateralSurplus, collatInfo.managerData.config);`
to `Surplus.processSurplus` before `forceApprove` and `swapExactInput`; Cyfrin verified it. It is
also the report's Recommended Mitigation. The PoC models the manager as a `MockManager` with
`release(to, amount)`, so the patch makes the same call, `manager.release(address(this), collateralSurplus)`,
on the line where the vulnerable file already noted the fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral.sol](patch/src/test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral.sol);
[test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral_patch.sol](test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `processSurplus` reverts, diamond holds 0, 8e6 yield stuck on the manager |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `processSurplus should revert for managed collat`; replaying the state, `processSurplus` processes 8e6, diamond 0, manager 108e6 |
| `test_patched_managedSurplusIsProcessed` (functionality) | PASS: fresh managed deployment processes its 3e6 yield, manager balance unchanged at 53e6; zero surplus still reverts with `no surplus` |
| `test_patched_unmanagedSurplusUnchanged` (functionality) | PASS: unmanaged collateral skips the release and processes its 8e6 surplus from the diamond's own balance |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops on the line where the manager releases the
surplus to the diamond before the self-swap.

---

## Sources

- [AuditVault finding #65528](https://github.com/Auditware/AuditVault/blob/main/findings/65528-surplusprocesssurplus-always-reverts-for-managed-collateral.md)
- [Cyfrin Parallel 3.1 v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-03-04-cyfrin-parallel3.1-v2.0.md)
- Fix: [parallel-parallelizer@2dfad62](https://github.com/parallel-protocol/parallel-parallelizer/commit/2dfad6252bf84c3b1d66607f8f9969a164bb26ff)
