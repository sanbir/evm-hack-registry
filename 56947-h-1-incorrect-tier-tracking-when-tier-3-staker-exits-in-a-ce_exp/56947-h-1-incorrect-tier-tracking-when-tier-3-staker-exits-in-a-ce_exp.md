# LayerEdge — Incorrect tier tracking when tier 3 staker exits

> **Vulnerability classes:** cross-contract-state-consistency · direct-drain · reward-accounting

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce_exp.sol](test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — one extra Tier-2 forever; protocol overpays APY (15% of MIN_STAKE / year) |
| **Protocol** | LayerEdge Staking |
| **Vulnerable code** | `LayerEdgeStaking._checkBoundariesAndRecord` — `isRemoval` branch when `new_t2 == old_t2` |
| **Bug class** | Off-by-one tier boundary on T3 exit |
| **Finding** | Sherlock 2025-05-layeredge · #56947 · H-1 · reporter **newspacexyz** |
| **Report** | [sherlock-audit/2025-05-layeredge-judging](https://github.com/sherlock-audit/2025-05-layeredge-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce.md) |
| **Status** | Fixed in [Layer-Edge/edgen-staking#7](https://github.com/Layer-Edge/edgen-staking/pull/7) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. With 15 stakers, tiers are correctly (3, 4, 8).
2. A Tier-3 staker fully unstakes → expected (2, 4, 8).
3. Because `new_t2 == old_t2`, the removal path only rewrites rank `new_t1 + new_t2` (6).
4. Rank 7 (the true last Tier-2) is never demoted → live tiers become **(2, 5, 7)**.
5. Protocol pays 35% APY to one extra staker instead of 20% → **450 EDGEN / year** overpay on MIN_STAKE.

---

## The vulnerable code

```solidity
// Handle case where Tier 2 count stays the same
else if (isRemoval) {
    _findAndRecordTierChange(new_t1 + new_t2, n); // @> VULN
    // FIX: _findAndRecordTierChange(old_t1 + old_t2, n);
}
```

From `edgen-staking/src/stake/LayerEdgeStaking.sol` (Sherlock audit commit).

---

## Root cause

On removal, when the Tier-2 *count* is unchanged, the code assumes the demotion boundary is `new_t1 + new_t2`. That is correct only when a T1/T2 staker left (shrinking the current T1+T2 set). When a **T3** leaves, the current T1+T2 set is still the *old* size, so the staker who must demote is at rank `old_t1 + old_t2`.

---

## Preconditions

- Enough stakers that a T3 exit keeps `new_t2 == old_t2` (classic: 15 → 14).
- Exiting user is currently Tier-3 (below the T1+T2 boundary).

---

## Attack walkthrough

1. Stake 15 users at MIN_STAKE → tiers 3/4/8 (add path fixed for a consistent start).
2. Rank-10 (T3) unstakes fully.
3. Boundary handler writes rank 6 only; rank 7 stays T2.
4. Measure one-year overpay on the extra T2: `MIN_STAKE * 15% = 450e18`.

---

## Diagrams

```mermaid
flowchart TD
    A["15 stakers: T1=3 T2=4 T3=8"] --> B["T3 staker unstakes"]
    B --> C["Expected: T1=2 T2=4 T3=8"]
    B --> D{"new_t2 == old_t2?"}
    D --> E["Update rank new_t1+new_t2 = 6"]
    E --> F["Rank 7 never demoted"]
    F --> G["Actual: T1=2 T2=5 T3=7"]
    G --> H["Protocol overpays 15% APY"]
```

---

## Impact

Incorrect tier tracking; protocol treasury pays higher Tier-2 APY to one staker who should be Tier-3. Ongoing until a later rebalance happens to touch the correct rank.

---

## Taxonomy

- `genome: cross-contract-state-consistency`, `direct-drain`
- `severity/high` · `sector/staking` · `platform/sherlock`

---

## Sources

- [AuditVault finding #56947](https://github.com/Auditware/AuditVault/blob/main/findings/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce.md)
- [Sherlock judging issue #83](https://github.com/sherlock-audit/2025-05-layeredge-judging/issues/83)
- Vulnerable source: `sherlock-audit/2025-05-layeredge` → `edgen-staking/src/stake/LayerEdgeStaking.sol` (`_checkBoundariesAndRecord`)
- Fix: [Layer-Edge/edgen-staking#7](https://github.com/Layer-Edge/edgen-staking/pull/7)

## Fix

**Demote the old Tier-2 boundary when a removal leaves the Tier-2 count unchanged.** On removal, when `new_t2 == old_t2`, `_checkBoundariesAndRecord` now records rank `old_t1 + old_t2` instead of `new_t1 + new_t2`. Storage layout and the external interface are unchanged. This is the fix LayerEdge shipped ([commit d1bf990](https://github.com/Layer-Edge/edgen-staking/commit/d1bf990cd48cd0cdb63435d1f609b0b80d904b6b), [PR 7](https://github.com/Layer-Edge/edgen-staking/pull/7)).

```diff
             else if (isRemoval) {
-                _findAndRecordTierChange(new_t1 + new_t2, n); // @> VULN: after T3 exit writes rank 6, not demoting rank 7 (last T2)
-                // FIX: _findAndRecordTierChange(old_t1 + old_t2, n); // demote the true old T2 boundary
+                _findAndRecordTierChange(old_t1 + old_t2, n); // FIX: demote the last T2 at the old boundary
+                // protocol fix: Layer-Edge/edgen-staking#7 records old_t1+old_t2 on this branch
             } else if (!isRemoval) {
```

**Why it stops the exploit.** After 15 minimum stakes the live tiers are 3/4/8. Rank 10 (Tier-3) then fully unstakes, so `n` is 14, `old_t1 + old_t2` is 7 and `new_t1 + new_t2` is 6. The patched branch records rank 7, so the staker who was the last Tier-2 is rewritten as Tier-3. Live tiers are 2/4/8. The PoC's `run()` still requires the buggy count of 5 Tier-2 stakers, so it reverts with `t2 bug not triggered`. `measureAndPayOverpayOneYear` is never reached, the exploit's EDGEN balance stays 0, and the 450 EDGEN overpay is not paid.

**Provenance.** Sherlock judging issue 83 listed no mitigation. LayerEdge shipped the removal-branch change in [commit d1bf990](https://github.com/Layer-Edge/edgen-staking/commit/d1bf990cd48cd0cdb63435d1f609b0b80d904b6b). The same commit also swapped the add-path ranks to `new_t1 + new_t2`; this PoC already applies that add-path change so the 15-staker start state is consistent, so only the removal-branch line is patched here.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce.sol](patch/src/test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce.sol); [test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce_patch.sol](test/56947-h-1-incorrect-tier-tracking-when-tier-3-staker-exits-in-a-ce_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_tier3ExitBreaksTierTracking` (control, original code) | PASS: live tiers 2/5/7; protocol overpay 450e18 EDGEN |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `t2 bug not triggered`; exploit EDGEN balance 0; rewards reserve still 100_000e18 |
| `test_patched_tier3ExitKeepsCorrectTiers` (honest Tier-3 exit) | PASS: after rank-10 unstake, live tiers 2/4/8; rank 7 demoted to Tier-3; overpay 0 |
| `test_patched_stakeAndUnstakeStillWork` (honest stake/unstake) | PASS: sole staker is Tier-1; full unstake returns 3000e18 and empties the tree |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same 15-stake / Tier-3 unstake against the fixed staking contract. "Go to the fix" stops on the removal-branch call that now records rank `old_t1 + old_t2`.
