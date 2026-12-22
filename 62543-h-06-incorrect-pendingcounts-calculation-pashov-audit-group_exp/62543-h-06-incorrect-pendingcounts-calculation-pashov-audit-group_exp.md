# RipIt: A single attacker spin with a large user-controlled _prizeCount over-reserves the entire p

> **Vulnerability classes:** vuln/locked-funds · vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group.md -->

## Root cause

A single attacker spin with a large user-controlled _prizeCount over-reserves the entire prize pool (prizePools[rarity].pendingCount inflated to == available), so a legitimate victim's spin(_,1) reverts InsufficientPrizes even though all prizes physically remain — a liveness DoS; over-reservation delta = reserved(3) − distributable-per-spin(1) = 2 prizes.

```solidity
        if (!rarityConfigs[rarity].active) return 0;

        uint256 weight = rarityConfigs[rarity].weight;
        uint256 pendingCount = (_prizeCount * weight) / totalRarityWeight; // @> user-controlled _prizeCount scales the reservation; a spin only ever distributes 1 prize

        if (_prizeCount > 1 && pendingCount == 0 && weight > 0) {
```

## Why it's exploitable here

A single attacker spin with a large user-controlled _prizeCount over-reserves the entire prize pool (prizePools[rarity].pendingCount inflated to == available), so a legitimate victim's spin(_,1) reverts InsufficientPrizes even though all prizes physically remain — a liveness DoS; over-reservation delta = reserved(3) − distributable-per-spin(1) = 2 prizes.

## Attack path

```mermaid
flowchart TD
  S0["Configure lottery parameters"]
  S1["View reserved prize count"]
  S2["Loop over rarity tiers"]
  S3["Read tier's pending count"]
  S4["Distributable is one per spin"]
  H["A single attacker spin with a large user-controlled _prizeCount over-r"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L99** — Configure lottery parameters: Setup: sets max rarity, total weight, available prizes, and per-tier weight for the harness.
2. **L114** — View reserved prize count: Setup: view returning how many prizes a rarity currently has reserved as pending.
3. **L127** — Loop over rarity tiers: Iterates rarity tiers to tally reservations across the prize pools.
4. **L138** — Read tier's pending count: Loads a rarity's current pending (reserved) count, which the attacker's spin will inflate to the full supply.
5. **L154** — Distributable is one per spin: A spin can actually hand out at most 1 prize — the mismatch against a large reservation is what causes over-reservation.
6. **L160** — Reserve scales with user _prizeCount: Root-cause: reservation scales with attacker-controlled `_prizeCount`, so a large value reserves the whole pool while only 1 prize is distributable per spin.
7. **L162** — Min-guarantee branch: The min-guarantee fallback reserves 1 when the weighted allocation rounds to 0, compounding the over-reservation from the line above.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A single attacker spin with a large user-controlled _prizeCount over-reserves the entire prize pool (prizePools[rarity].pendingCount inflate**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Reserve exactly one prize per spin, whatever _prizeCount the caller passes.**
`calculatePendingPrizesForRarity()` no longer multiplies the caller's `_prizeCount` into the
reservation: every spin reserves one prize for the first active rarity, the path the function
already took for single-prize spins. `spin()`, the storage layout and the external interface are
unchanged.

```diff
-    function calculatePendingPrizesForRarity(uint256 _prizeCount, uint8 rarity) internal view returns (uint256) {
-        if (_prizeCount == 1) {
-            // For single prizes, prioritize first active rarity
-            return rarity == 1 && rarityConfigs[1].active ? 1 : 0;
-        }
-
-        if (!rarityConfigs[rarity].active) return 0;
-
-        uint256 weight = rarityConfigs[rarity].weight;
-        uint256 pendingCount = (_prizeCount * weight) / totalRarityWeight; // @> user-controlled _prizeCount scales the reservation; a spin only ever distributes 1 prize
-
-        if (_prizeCount > 1 && pendingCount == 0 && weight > 0) {
-            pendingCount = 1;
-        }
-
-        return pendingCount;
+    function calculatePendingPrizesForRarity(uint256, uint8 rarity) internal view returns (uint256) {
+        // FIX: a spin hands out at most one prize, so it reserves exactly one (first
+        // active rarity, as the single-prize path did), whatever `_prizeCount` says.
+        return rarity == 1 && rarityConfigs[1].active ? 1 : 0;
     }
```

**Why it stops the exploit.** The attack is one `spin(10, 3)` that reserves all 3 prizes in the
pool, so the next player's `spin(10, 1)` reverts `InsufficientPrizes`. With the fix that spin
reserves 1 prize, leaving 2 free; the exploit's own check that it reserved the whole pool fails
and `run()` reverts with `attacker did not reserve whole pool`. A player spinning after a
large-`_prizeCount` spin succeeds, and the pool still refuses a spin once all 3 prizes are
reserved.

**Provenance.** The Pashov report
([RipIt security review, H-06](https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-04-25.md))
recommends only to revisit the `pendingCount` calculation, and states that one spin always
distributes one prize. RipIt marked the finding Resolved, but its fixes-review commit is in a
private repository, so the shipped code could not be checked. The concrete change is ours: it
applies the report's stated rule (one spin, one prize) by always using the function's existing
single-prize branch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group.sol](patch/src/test/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group.sol);
[test/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group_patch.sol](test/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_userControlledPrizeCount_overReservesAndDoSesSpins` (control, original code) | PASS: one spin reserves 3 of 3 prizes; the victim's `spin(10, 1)` reverts `InsufficientPrizes` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker did not reserve whole pool`; nothing reserved, no victim revert |
| `test_patched_victimSpinAfterLargePrizeCountSpin` (functionality) | PASS: `spin(10, 3)` reserves 1; the victim's `spin(10, 1)` succeeds (2 reserved, 3 in the pool) |
| `test_patched_spinsReserveOneEachUntilPoolFull` (functionality) | PASS: three spins reserve one prize each; a fourth reverts `InsufficientPrizes` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the line where the attacker's
spin now reserves one prize instead of three.
