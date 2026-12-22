# RipIt: A spin with prizeCount=2 makes SpinLottery's min-guarantee reserve the lone scarce high-ra

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au.md -->

## Root cause

A spin with prizeCount=2 makes SpinLottery's min-guarantee reserve the lone scarce high-rarity prize (whose weighted allocation is 0), locking the whole supply as pending so every subsequent user's spin reverts InsufficientPrizes — a temporary DoS; 1 scarce prize is marked locked to the SINK and UserB's spin actually reverts, while deleting the min-guarantee line lets UserB spin succeed.

```solidity
        uint256 pendingCount = (_prizeCount * weight) / totalWeight;

        // Ensure at least some prizes are allocated if weights allow it
        if (_prizeCount > 1 && pendingCount == 0 && weight > 0) { // @> min-guarantee reserves a scarce prize even when the weighted allocation is 0 -> locks the whole scarce supply
            pendingCount = 1;
        }
```

## Why it's exploitable here

A spin with prizeCount=2 makes SpinLottery's min-guarantee reserve the lone scarce high-rarity prize (whose weighted allocation is 0), locking the whole supply as pending so every subsequent user's spin reverts InsufficientPrizes — a temporary DoS; 1 scarce prize is marked locked to the SINK and UserB's spin actually reverts, while deleting the min-guarantee line lets UserB spin succeed.

## Attack path

```mermaid
flowchart TD
  S0["Configure a rarity tier"]
  S1["Sum active rarity weights"]
  S2["Read total active weight"]
  S3["Min-guarantee reserves a scarce prize"]
  S4["Loop over rarity tiers"]
  H["A spin with prizeCount=2 makes SpinLottery's min-guarantee reserve the"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L78** — Configure a rarity tier: Setup: admin sets a rarity's weight, price, and prize supply — the scarce high-rarity tier gets very few prizes.
2. **L94** — Sum active rarity weights: Setup: helper that totals the weights of all active rarities, used to size each spin's allocation.
3. **L111** — Read total active weight: Caches the summed active weight before computing how many prizes each rarity should reserve for this spin.
4. **L115** — Min-guarantee reserves a scarce prize: Root-cause: this min-guarantee force-reserves 1 prize whenever a weighted allocation rounds to 0, locking the lone scarce prize's whole supply as pending.
5. **L126** — Loop over rarity tiers: Iterates every rarity tier to accumulate the reservations computed above.
6. **L135** — Check tier has reservations: Gates the commit on tiers that actually reserved prizes this spin.
7. **L149** — Commit reserved pending counts: Adds the reserved amounts into each pool's `pendingCount`; the force-reserved scarce prize now sits locked, so later spins revert InsufficientPrizes.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A spin with prizeCount=2 makes SpinLottery's min-guarantee reserve the lone scarce high-rarity prize (whose weighted allocation is 0), locki**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Drop the forced one-prize minimum from the per-rarity reservation.** `calculatePendingPrizesForRarity`
now returns the weight-proportional allocation as is: a rarity whose share of a spin rounds down
to 0 reserves nothing. Nothing else changes: `spin()`, its availability check, the storage
layout and the external interface are the same.

```diff
         uint256 totalWeight = _totalActiveWeight();
         uint256 pendingCount = (_prizeCount * weight) / totalWeight;
 
-        // Ensure at least some prizes are allocated if weights allow it
-        if (_prizeCount > 1 && pendingCount == 0 && weight > 0) { // @> min-guarantee reserves a scarce prize even when the weighted allocation is 0 -> locks the whole scarce supply
-            pendingCount = 1;
-        }
-
+        // FIX: no forced minimum. A rarity whose weighted allocation rounds down to 0
+        // reserves nothing, so one spin cannot lock a scarce rarity's whole supply.
         return pendingCount;
     }
```

**Why it stops the exploit.** UserA's 2-prize spin earns the rare tier (weight 5 of 100) a share of
(2 * 5) / 100 = 0. The removed branch turned that 0 into 1 and locked the rare tier's only prize as
pending. Now the rare pool's `pendingCount` stays 0 (only the common tier reserves its 1 prize),
UserB's spin passes the availability check instead of reverting with `InsufficientPrizes`, and the
exploit's own harm check `require(lockedScarcePrizes == 1)` reverts with "scarce prize should be
locked". A spin large enough to earn a rare prize by weight (20 prizes: 19 common, 1 rare) still
reserves it, and the availability check still stops a second such spin from over-reserving the
one rare prize.

**Provenance.** Pashov's H-04 only recommends refining the locking logic; in the published report
the Recommendations paragraph under H-04 carries text from an unrelated fee-collection finding. The
finding is marked Resolved at the fixes-review commit `2c22ac3` of `ripdotfun/rip-it-core`, which
was not inspected for this patch. The concrete change is ours: remove the minimum-guarantee branch
the finding names, so reservations follow the weights. It is the same change as the PoC's
`SpinLotteryFixed` control contract, which stays as it was.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au.sol](patch/src/test/62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au.sol);
[test/62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au_patch.sol](test/62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pendingLockDoS_locksScarcePrizeAndBlocksNextUser` (control, original code) | PASS: 1 of 1 rare prize locked as pending, UserB's spin reverts, 1 locked-prize marker at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "scarce prize should be locked"; no prize locked, no DoS, no marker |
| `test_patched_nextUserCanSpin` (attack steps one by one) | PASS: after UserA's spin the rare pool has 0 pending; UserB's spin is served (common pending 1, then 2) |
| `test_patched_weightedReservationStillWorks` (functionality) | PASS: a 20-prize spin reserves 19 common + 1 rare; a second 20-prize spin reverts `InsufficientPrizes`; a 2-prize spin is still served |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the rare tier's weighted allocation,
which now stays 0 instead of being forced to 1.
