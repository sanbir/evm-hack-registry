# LayerEdge — When stakerCountInTree increases, some users receive less interest

> **Vulnerability classes:** reward-accounting · logic/reward-calculation · fix-arithmetic

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/56948-h-2-when-stakercountintree-increases-some-users-may-receive_exp.sol](test/56948-h-2-when-stakercountintree-increases-some-users-may-receive_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56948-h-2-when-stakercountintree-increases-some-users-may-receive.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — rank-7 staker stuck on Tier-3, earns 20% APY instead of 35% |
| **Protocol** | LayerEdge Staking |
| **Vulnerable code** | `LayerEdgeStaking._checkBoundariesAndRecord` — `!isRemoval` branch when `new_t2 == old_t2` |
| **Bug class** | Missed promotion at new T2 boundary on stake |
| **Finding** | Sherlock 2025-05-layeredge · #56948 · H-2 · reporter **lukris02** |
| **Report** | [sherlock-audit/2025-05-layeredge-judging](https://github.com/sherlock-audit/2025-05-layeredge-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/56948-h-2-when-stakercountintree-increases-some-users-may-receive.md) |
| **Status** | Valid high; mitigation proposed in finding |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Staking grows from 14 → 15 users: tiers should go (2,4,8) → (3,4,8).
2. Rank 7 must promote T3 → T2.
3. Because `new_t2 == old_t2`, the add path only updates `old_t1 + old_t2` (rank 6).
4. Rank 7 stays Tier-3 → **20% APY instead of 35%** → **450 EDGEN underpaid per year** on MIN_STAKE.

---

## The vulnerable code

```solidity
} else if (!isRemoval) {
    _findAndRecordTierChange(old_t1 + old_t2, n); // @> VULN
    // FIX: _findAndRecordTierChange(new_t1 + new_t2, n);
}
```

From `edgen-staking/src/stake/LayerEdgeStaking.sol#L896-897` (Sherlock audit tree).

---

## Root cause

When `stakerCountInTree` increases and the Tier-2 *count* is unchanged, the T1+T2 boundary can still move because Tier-1 grew. The code only refreshes the *old* boundary rank, missing the new boundary that should be promoted from T3 to T2.

---

## Preconditions

- A stake that increases `stakerCountInTree` where `new_t2 == old_t2` but `new_t1 + new_t2 > old_t1 + old_t2` (e.g. 14 → 15).

---

## Attack walkthrough

1. Stake 15 users in order (passes through the buggy 14→15 transition).
2. User at rank 7 still has stored Tier-3.
3. One-year claim at 20% APY pays 600e18 instead of 1050e18.
4. Shortfall **450e18** remains in the rewards reserve.

---

## Diagrams

```mermaid
flowchart TD
    A["14 stakers: T1=2 T2=4 T3=8"] --> B["15th staker joins"]
    B --> C["Expected: T1=3 T2=4 T3=8"]
    C --> D["Rank 7 should be T2"]
    B --> E{"new_t2 == old_t2?"}
    E --> F["Update only old_t1+old_t2 = 6"]
    F --> G["Rank 7 stays T3"]
    G --> H["User earns 20% not 35% APY"]
```

---

## Impact

Eligible stakers permanently under-earn until some later boundary touch rewrites their tier. Concrete underpayment: 15 percentage points of stake per year.

---

## Taxonomy

- `genome: reward-accounting`, `logic/reward-calculation`, `loss-of-funds/reward-theft`
- `severity/high` · `sector/staking` · `platform/sherlock`

---

## Sources

- [AuditVault finding #56948](https://github.com/Auditware/AuditVault/blob/main/findings/56948-h-2-when-stakercountintree-increases-some-users-may-receive.md)
- [Sherlock judging issue #230](https://github.com/sherlock-audit/2025-05-layeredge-judging/issues/230)
- Vulnerable source: `sherlock-audit/2025-05-layeredge` → `edgen-staking/src/stake/LayerEdgeStaking.sol#L896`

## Fix

**Promote the new T2 boundary when stakerCountInTree increases.** On add, when `new_t2 == old_t2`,
`_checkBoundariesAndRecord` now records rank `new_t1 + new_t2` instead of `old_t1 + old_t2`.
Storage layout and the external interface stay the same. This is the add-path half of the fix
LayerEdge shipped ([PR #7](https://github.com/Layer-Edge/edgen-staking/pull/7), commit
[d1bf990](https://github.com/Layer-Edge/edgen-staking/commit/d1bf990cd48cd0cdb63435d1f609b0b80d904b6b)).

```diff
             } else if (!isRemoval) {
-                _findAndRecordTierChange(old_t1 + old_t2, n); // @> VULN: only old boundary; misses new_t1+new_t2 promotion (rank 7 on 14→15)
+                _findAndRecordTierChange(new_t1 + new_t2, n); // FIX: new T1+T2 boundary (protocol PR #7); was old_t1+old_t2
                 // FIX: _findAndRecordTierChange(new_t1 + new_t2, n);
             }
```

**Why it stops the exploit.** Going from 14 to 15 stakers keeps `new_t2 == old_t2` (both 4) while
`new_t1` grows from 2 to 3, so the T2 boundary moves from rank 6 to rank 7. The patched add path
records rank 7, which promotes the 7th staker from Tier-3 to Tier-2. `run()` then hits
`require(staking.getTier(victim) == 3, "still T3")`, which reverts because that staker is now
Tier-2. The revert rolls the 15 stakes back: no one-year claim runs, the exploit skims 0 EDGEN,
and the 450e18 shortfall is never produced. An honest 15-staker tree still stakes, rank 7 is
Tier-2 at 35% APY, and `claimOneYear` pays 1050e18.

**Provenance.** Sherlock judging lists [Layer-Edge/edgen-staking PR #7](https://github.com/Layer-Edge/edgen-staking/pull/7)
as the protocol fix for H-2. Commit d1bf990 swaps the T2-same-count ranks: on add it records
`new_t1 + new_t2`, on removal `old_t1 + old_t2`. The finding's sample mitigation kept the old
call and added the new one; this patch follows the shipped replacement. PR #7 also swapped the
removal branch (H-1); that half is omitted because this finding is the increase case. The
write-up Status line still says the mitigation was only proposed; the protocol later merged PR #7.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/56948-h-2-when-stakercountintree-increases-some-users-may-receive.sol](patch/src/test/56948-h-2-when-stakercountintree-increases-some-users-may-receive.sol);
[test/56948-h-2-when-stakercountintree-increases-some-users-may-receive_patch.sol](test/56948-h-2-when-stakercountintree-increases-some-users-may-receive_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_missedPromotionUnderpaysInterest` (control, original code) | PASS: rank 7 stays Tier-3, victimInterest 600e18, underpay 450e18 skimmed to Exploit |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `still T3`; stakes roll back, Exploit holds 0 EDGEN, rewards reserve stays 100_000e18 |
| `test_patched_rank7PromotedAndPaidTier2Interest` (functionality) | PASS: 15 honest stakes, rank 7 is Tier-2 at 35% APY, one-year claim pays 1050e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed staking contract. "Go to the fix" stops on the 15th stake's add-path
update that now records rank 7.
