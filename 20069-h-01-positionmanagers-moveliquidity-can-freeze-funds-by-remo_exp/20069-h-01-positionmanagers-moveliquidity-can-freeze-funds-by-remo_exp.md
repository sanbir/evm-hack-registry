# Ajna Protocol — PositionManager's `moveLiquidity` freezes residual LP on partial moves

> **Vulnerability classes:** vuln/dos/frozen-funds · impact/locked-funds
>
> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — residual LP after a partial `moveQuoteToken` is permanently frozen |
| **Protocol** | [Ajna Protocol](https://www.ajna.finance/) — PositionManager |
| **Vulnerable code** | `PositionManager.moveLiquidity` — unconditional `positionIndex.remove(fromIndex)` |
| **Bug class** | State desync: index dropped before partial LP reduction completes |
| **Finding** | Code4rena — Ajna, 2023-05 · #20069 · [H-01] · reporter **hyh** |
| **Report** | [code4rena.com/reports/2023-05-ajna](https://code4rena.com/reports/2023-05-ajna) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo.md) |
| **Compiler** | `^0.8.24` (PoC) |

## TL;DR

1. `moveLiquidity` removes `fromIndex` from `positionIndexes` **before** calling `pool.moveQuoteToken`.
2. `moveQuoteToken` can move only part of the requested quote when deposit is the binding constraint.
3. `fromPosition.lps` is reduced by the partial amount but the index is already gone.
4. Residual LP is untracked → redeem/move paths cannot touch it → **permanent freeze**.

## The vulnerable code

```solidity
// remove bucket index from which liquidity is moved from tracked positions
if (!positionIndex.remove(params_.fromIndex)) revert RemovePositionFailed(); // @> VULN
// ... later ...
fromPosition.lps -= vars.lpbAmountFrom; // residual may remain > 0
```

## Root cause

The index set is updated as if the move were always complete. Liquidity constraints in the pool make partial moves real; the PositionManager does not re-check residual LP before dropping the index.

## Attack walkthrough

1. Memorialized position holds 100e18 LP; bucket deposit available is only 40e18.
2. Owner calls `moveLiquidity` → index removed, only 40e18 LP moved.
3. 60e18 residual remains at `fromIndex` with no set membership → redeem freezes.

## Diagrams

```mermaid
flowchart TD
    A[Memorialized LP 100e18 at fromIndex] --> B[moveLiquidity]
    B --> C["positionIndex.remove(fromIndex)"]
    C --> D["moveQuoteToken: only 40e18 deposit available"]
    D --> E["fromPosition.lps residual = 60e18"]
    E --> F["fromIndex not in set - residual unredeemable"]
    F --> G[Permanent fund freeze]
```

## Impact

Permanent freeze of residual LP for the NFT beneficiary whenever a partial quote move occurs.

## Fix

**Revert moveLiquidity unless memorialized LP is fully redeemed.** After `moveQuoteToken` returns, `moveLiquidity` reverts with `RemovePositionFailed` unless the LP redeemed equals `fromPosition.lps`. Storage layout and the external interface stay the same. This is the check Ajna shipped ([ajna-core `0f59e780`, `PositionManager.sol` L345](https://github.com/ajna-finance/ajna-core/blob/0f59e78031af76d62ad575c18405eb325b28849f/src/PositionManager.sol#L345)).

```diff
         if (!positionIndex.remove(params_.fromIndex)) revert RemovePositionFailed(); // @> VULN: removes fromIndex BEFORE move, even when move will be partial and residual LP remains
-        // FIX: only remove after move if residual fromPosition.lps is dust/zero.
+        // The removal commits only when the check below passes; a partial redemption reverts the call.

         positionIndex.add(params_.toIndex);

         (uint256 lpbAmountFrom, uint256 lpbAmountTo) =
             pool.moveQuoteToken(maxQuote, params_.fromIndex, params_.toIndex, params_.expiry);
+
+        // Ajna ships this check: memorialized LP must be fully redeemed, or the move reverts.
+        // (PositionManager.sol: if (vars.fromLP != vars.lpbAmountFrom) revert RemovePositionFailed();)
+        if (fromPosition.lps != lpbAmountFrom) revert RemovePositionFailed();

         // update position LP state
-        fromPosition.lps -= lpbAmountFrom; // residual can remain > 0 while index already removed — frozen
+        fromPosition.lps -= lpbAmountFrom; // reached only when the amounts match, so no residual remains
         positions[params_.tokenId][params_.toIndex].lps += lpbAmountTo;
         positions[params_.tokenId][params_.toIndex].depositTime = depositTime;
```

**Why it stops the exploit.** The attack calls `moveLiquidity` when the bucket can redeem only 40e18 of the 100e18 memorialized LP. `fromPosition.lps != lpbAmountFrom` (100e18 != 40e18), so the call reverts with `RemovePositionFailed`. The index removal and the pool transfer roll back. `fromIndex` stays tracked, `redeemResidual` returns 100e18, and the pool's lender LP at `fromIndex` is still 100e18. Profit stays 0.

**Provenance.** Code4rena H-01 ([issue 503](https://github.com/code-423n4/2023-05-ajna-findings/issues/503)), confirmed by ith-harvey, recommended reverting when a remainder sits above a dust threshold. Ajna's shipped function compares the amounts exactly: `if (vars.fromLP != vars.lpbAmountFrom) revert RemovePositionFailed()`. This synthetic uses a 1:1 rate and has no rounding dust, so that equality is the same check. The deposit-time update in the shipped function is the separate H-02 fix and is outside this patch.

**Verified with Foundry.** The patched copy is [patch/src/test/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo.sol](patch/src/test/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo.sol). [test/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo_patch.sol](test/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_partialMoveFreezesResidualLP` (control, original code) | PASS: residual 60e18, 40e18 moved to `toIndex`, `fromIndex` dropped, redeem reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `RemovePositionFailed`; 100e18 LP stays at `fromIndex`; `redeemResidual` returns 100e18; pool LP unmoved |
| `test_patched_fullMoveClearsAndTracksDestination` (full deposit) | PASS: 10e18 LP moves, residual 0, `fromIndex` dropped, `toIndex` tracked |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `moveLiquidity`. "Go to the fix" stops on the `fromPosition.lps != lpbAmountFrom` check that reverts the partial move.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo.md
- Report: https://code4rena.com/reports/2023-05-ajna
- Repo@commit: code-423n4/2023-05-ajna@276942bc2f97488d07b887c8edceaaab7a5c3964 (`ajna-core/src/PositionManager.sol`)

Taxonomy: `[[frozen-funds]]` · `[[locked-funds]]` · `severity/high` · `sector/lending`
