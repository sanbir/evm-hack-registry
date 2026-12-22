# SpinLottery: prize-lock/weight mismatch bricks higher-rarity spins

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/[[RipIt]]-security-review_2025-04-25.md -->

## Root cause

Prize locking does not reserve a prize for every weighted rarity, so a spin whose VRF value maps to a higher rarity with no locked prize reverts in fulfillRandomness - the user's paid spinCost is permanently stuck (DoS).

```solidity
        // Iterate through rarities to find where the random value lands
        for (uint8 i = 1; i <= maxRarityId; i++) {
            RarityConfig memory config = rarityConfigs[i];
            if (config.active) {
                cumulativeWeight += config.weight; // @> VULN (this line)
```

## Why it's exploitable here

Prize locking does not reserve a prize for every weighted rarity, so a spin whose VRF value maps to a higher rarity with no locked prize reverts in fulfillRandomness - the user's paid spinCost is permanently stuck (DoS).

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Step"]
  S2["Step"]
  S3["Step"]
  S4["Vulnerable line"]
  H["Prize locking does not reserve a prize for every weighted ra"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L67** — Step: Executes `function setRarity(uint8 id, bool active, uint128 basePrice, uint256 weight) external {`
2. **L84** — Step: Executes `for (uint8 i = 1; i <= maxRarityId; i++) {`
3. **L91** — Step: Executes `if (totalRarityWeight == 0) revert InvalidWeightConfiguration();`
4. **L103** — Step: Executes `for (uint8 i = 1; i <= maxRarityId; i++) {`
5. **L106** — Vulnerable line: Executes `cumulativeWeight += config.weight;`
6. **L123** — Step: Executes `lockedPrizes[i] += 1;`
7. **L134** — Step: Executes `lockedPrizes[rarity] -= 1;`

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Reserve a prize in every active rarity when a spin is locked.** `lockPrizesForSpin()` now locks
one prize in every active rarity instead of one in each of the first `prizeCount` rarities, and
`fulfillRandomness()` awards the drawn prize and releases the spin's other reservations.
`calculateSpinCost()`, `determineRarity()`, the storage layout and the interface are unchanged
(the `prizeCount` parameter stays, unused). This is the lock RipIt shipped, as described by
Pashov's follow-up review of the fixed code
([RipIt review 2025-05-10](https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-05-10.md)).

```diff
-    // ── faithful double of the buggy lock: ignores weight proportions. With
-    //    prizeCount = 1 it reserves a prize only for rarity 1 (the `1:0:0` case
-    //    described in the finding); higher rarities are left with zero. ──
-    function lockPrizesForSpin(uint256 prizeCount) external {
+    // ── PATCHED lock: determineRarity can draw ANY active rarity, so a spin
+    //    reserves one prize in EVERY active rarity, whatever prizeCount is
+    //    (`1:1:1` for the finding's 80/10/10 split instead of `1:0:0`). ──
+    function lockPrizesForSpin(uint256 /* prizeCount */) external {
         for (uint8 i = 1; i <= maxRarityId; i++) {
-            if (i <= prizeCount) {
+            if (rarityConfigs[i].active) { // FIX: back every rarity the weighted draw can land on
                 lockedPrizes[i] += 1;
             }
         }
@@
     function fulfillRandomness(uint256 randomValue) external returns (uint8) {
         uint8 rarity = determineRarity(randomValue);
         require(lockedPrizes[rarity] > 0, "PrizeNotLocked");
-        lockedPrizes[rarity] -= 1;
+        for (uint8 i = 1; i <= maxRarityId; i++) if (lockedPrizes[i] > 0) lockedPrizes[i] -= 1; // FIX: award the drawn prize, release the spin's other reservations
         return rarity;
     }
```

**Why it stops the exploit.** The attack needs a spin whose lock is `1:0:0` while the weighted
draw can still return rarity 2 or 3. With the fix, `lockPrizesForSpin(1)` on the 80/10/10 split
locks `1:1:1`, so whichever rarity the VRF value lands on has a reserved prize. The exploit's own
check for the unbacked lock fails and `run()` reverts with `lock not 1:0:0`; no stuck spin cost
is recorded. Run without that check, the same spin (cost 0.023e18) with VRF value 85 settles on
rarity 2 instead of reverting with `PrizeNotLocked`, and all three reservations are released.

**Provenance.** The H-03 recommendation is only "Revise the logic of lock mechanism", and the
finding is marked Resolved. The fix-review commit (`2c22ac3f` in `ripdotfun/rip-it-core`) is not
public. Pashov's follow-up review of that commit describes the shipped lock: one `spin()` sets
`pendingCount` to 1 in every rarity pool (L-21), and `fulfillRandomness()` decreases
`pendingCount` for every active rarity (L-18). The patch applies that shape to this PoC's lock
double. Releasing only rarities that hold a reservation, instead of every currently active
rarity, is our change: it avoids the underflow L-18 describes when a rarity is activated between
the lock and the settlement.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo.sol](patch/src/test/62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo.sol);
[test/62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo_patch.sol](test/62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_prizeLockWeightMismatch_dos` (control, original code) | PASS: lock is `1:0:0`, the rarity-2 spin cannot settle; stuck spin cost 0.023e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `lock not 1:0:0`; no stuck spin cost recorded |
| `test_patched_higherRaritySpinSettles` (the exploit's step without its check) | PASS: lock is `1:1:1`, VRF value 85 settles on rarity 2, all reservations released |
| `test_patched_spinsSettleForEveryRarity` (lottery still works) | PASS: rarities 1, 2 and 3 each settle, no reservation leaks, two spins in flight settle, an inactive rarity is neither locked nor drawn, an unlocked spin still reverts with `PrizeNotLocked` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed lock. "Go to the fix" stops where rarity 2 gets its reserved prize.
