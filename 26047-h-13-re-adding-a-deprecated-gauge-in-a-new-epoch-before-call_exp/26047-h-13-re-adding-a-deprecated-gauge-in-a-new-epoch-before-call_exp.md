# Maia DAO — Re-adding a deprecated gauge in a new epoch before queueRewardsForCycle() leaves gauges without rewards

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/dos/frozen-funds · vuln/timing/stale-cycle-read

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call_exp.sol](test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — re-adding a deprecated gauge in a new cycle before rewards are queued makes the reward math read a stale (too-low) total weight, over-allocating the pool so a gauge's `getAccruedRewards` reverts and its rewards are frozen (also front-runnable to DoS a chosen gauge) |
| **Protocol** | [Maia DAO](https://maiadao.io/) — ERC-20 Gauges / FlywheelGaugeRewards |
| **Vulnerable code** | `ERC20Gauges._addGauge` → `_writeGaugeWeight(_totalWeight, _add112, weight, currentCycle)` vs `_getStoredWeight` |
| **Bug class** | Stale-cycle read: the re-add bumps `_totalWeight.currentCycle` to the current cycle, so the stored (old) total is used |
| **Finding** | Code4rena — Maia, 2023-05 · #26047 · [H-13] · reporter **Voyvoda** |
| **Report** | [code4rena.com/reports/2023-05-maia](https://code4rena.com/reports/2023-05-maia) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.md) |
| **Status** | Audit finding — confirmed and addressed by Maia. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps the
`ERC20Gauges` weight/cycle accounting (`_addGauge`, `_writeGaugeWeight`,
`_getStoredWeight`, `calculateGaugeAllocation`) and the `FlywheelGaugeRewards`
queue/claim logic (`queueRewardsForCycle`, `_queueRewards`, `getAccruedRewards`)
verbatim; the minter stream is a fixed per-cycle mint and time is a settable clock
(so cycles advance without cheatcodes).

---

## TL;DR

1. When a gauge is deprecated (`removeGauge`), its weight is subtracted from
   `_totalWeight` but the gauge's own vote weight is **preserved** in storage.
2. Re-adding it (`addGauge` → `_addGauge`) re-applies that preserved weight with
   `_writeGaugeWeight(_totalWeight, _add112, weight, currentCycle)` — which sets
   `_totalWeight.currentCycle = currentCycle`.
3. If the re-add happens in a **new cycle but before `queueRewardsForCycle`**, then
   `calculateGaugeAllocation`'s `_getStoredWeight(_totalWeight, currentCycle)` takes
   the `currentCycle < currentCycle == false` branch and returns the **stale
   `storedWeight`** (the total *before* the re-add), while each gauge's own weight
   still reads at full value.
4. Per-gauge allocations therefore sum to **more than the reward pool** (here 4/3×),
   so the last gauge(s) to call `getAccruedRewards` **revert** — their rewards are frozen.
5. In the PoC (2 gauges, 25%/75%): the re-added 25% gauge takes 33.3e18 of the 100e18
   pool; the **75% whale** is booked 100e18 but only 66.7e18 remains → its claim reverts.

---

## The vulnerable code

`_addGauge` re-adds the preserved weight at the current cycle (verbatim):

```solidity
weight = _getGaugeWeight[gauge].currentWeight;
if (weight > 0) {
    _writeGaugeWeight(_totalWeight, _add112, weight, currentCycle); // @> sets _totalWeight.currentCycle = currentCycle
}
```

`_getStoredWeight` then returns the stale stored total this cycle (verbatim):

```solidity
function _getStoredWeight(Weight storage gaugeWeight, uint32 currentCycle) internal view returns (uint112) {
    return gaugeWeight.currentCycle < currentCycle ? gaugeWeight.currentWeight : gaugeWeight.storedWeight;
    //                              ^ false after the re-add -> returns the OLD storedWeight
}
```

---

## Root cause

`_getStoredWeight` assumes that if a `Weight`'s `currentCycle` equals the query cycle,
its `currentWeight` is not yet "committed" for this cycle and the `storedWeight`
should be used. The re-add writes `_totalWeight` at the current cycle, tripping that
condition, so the freshly increased total is ignored while each gauge's weight (last
written in an earlier cycle) is read at full value — an inconsistent snapshot that
over-allocates rewards.

## Attack walkthrough

From [output.txt](output.txt): two gauges split 25% / 75%, reward pool 100e18/cycle.

1. **Cycle 1** (normal): both gauges queue and collect (25 / 75).
2. The 25% gauge is **deprecated** (`removeGauge`) — its vote weight stays in storage.
3. **Cycle 2** (normal): only the 75% gauge is active; it collects 100.
4. **Cycle 3**: the 25% gauge is **re-added before** `queueRewardsForCycle`. The re-add
   sets `_totalWeight.currentCycle` to cycle 3, so the queue reads the **stale total
   (3e18)** instead of 4e18.
5. Allocations: 25% gauge = 100·1e18/3e18 = **33.3e18**, 75% gauge = 100·3e18/3e18 =
   **100e18** (sum 133e18 > 100e18 pool).
6. **Harm:** the re-added gauge collects 33.3e18 first; the **75% whale** then tries to
   collect its booked 100e18 but only 66.7e18 remains → `getAccruedRewards` reverts and
   the whale's rewards are frozen for the cycle. A malicious actor can front-run to force
   this on a chosen gauge.

## Diagrams

```mermaid
flowchart TD
    A[2 gauges: 25% / 75%, pool 100e18/cycle] --> B[Cycle 1 normal: both collect]
    B --> C[removeGauge small: weight preserved, total 4e18 -> 3e18]
    C --> D[Cycle 2 normal: whale collects 100]
    D --> E[Cycle 3: addGauge small BEFORE queue]
    E --> F[re-add writes _totalWeight at currentCycle -> currentCycle NOT < currentCycle]
    F --> G[_getStoredWeight returns STALE total 3e18, gauge weights read full]
    G --> H[allocations: small 33.3 + whale 100 = 133 > 100 pool]
    H --> I[small collects 33.3 -> 66.7 left]
    I --> J[whale getAccruedRewards reverts -> rewards frozen]
```

## Impact

- **Frozen rewards:** one or more gauges cannot withdraw their earned rewards for the
  cycle (`getAccruedRewards` reverts on the over-allocated pool).
- **Targeted DoS:** a malicious actor can watch for a re-add and front-run
  `getAccruedRewards` for every gauge except a chosen "whale", guaranteeing the whale is
  the one left short.

## Remediation

Only re-add gauges **after** rewards are queued in a cycle, or write the re-added weight
against the previous cycle so `_getStoredWeight` returns the correct current total. Maia
confirmed and addressed the finding.

## Fix

**Reject gauge add and remove until this cycle's rewards are queued.** `addGauge` and `removeGauge` revert with `RewardsNotQueued` when the floor of the current cycle is newer than `FlywheelGaugeRewards.gaugeCycle`. The weight write inside `_addGauge` is unchanged. One `rewards` reference is appended after `mockNow`; the function arguments are unchanged. This is the gate Maia shipped on `BaseV2GaugeManager` ([commit 15ba5ab](https://github.com/Maia-DAO/eco-c4-contest/commit/15ba5ab586e5778e5aaa1e851ff9471213b034ad)).

```diff
     error InvalidGaugeError();
+    error RewardsNotQueued();

+    FlywheelGaugeRewards public rewards;

+    function bindRewards(FlywheelGaugeRewards fw) external {
+        require(address(rewards) == address(0) && address(fw) != address(0));
+        rewards = fw;
+    }
+
+    modifier rewardsAreQueuedForThisCycle() {
+        uint32 queuedCycle = rewards.gaugeCycle();
+        uint256 currentCycle = (uint256(_now()) / gaugeCycleLength) * gaugeCycleLength;
+        if (currentCycle > queuedCycle) revert RewardsNotQueued();
+        _;
+    }
-    function addGauge(address gauge) external returns (uint112) {
+    function addGauge(address gauge) external rewardsAreQueuedForThisCycle returns (uint112) {
-    function removeGauge(address gauge) external {
+    function removeGauge(address gauge) external rewardsAreQueuedForThisCycle {
-        gaugeCycle = 0; // seed
+        gaugeCycle = (_gaugeToken.mockNow().toUint32() / gaugeCycleLength) * gaugeCycleLength;
+        _gaugeToken.bindRewards(FlywheelGaugeRewards(address(this)));
```

**Why it stops the exploit.** `run()` re-adds the deprecated 25% gauge in a new cycle before `queueRewardsForCycle`. That cycle's floor is newer than `gaugeCycle` (still the previous cycle), so `addGauge` reverts with `RewardsNotQueued` before `_writeGaugeWeight` updates `_totalWeight`. The stale 3e18 total is never read. The call rolls back: total weight stays 4e18, the reward token balance of the flywheel stays 0, and the whale is not booked 100e18 against a short pool. On the original code the same sequence books the small gauge `33333333333333333333` and the whale `100000000000000000000` out of a 100e18 pool; after the small gauge collects, `66666666666666666667` remains and the whale's claim reverts.

**Provenance.** Code4rena H-13 (issue 639) recommended re-adding gauges only after rewards are queued for the cycle. Maia shipped `rewardsAreQueuedForThisCycle` on `BaseV2GaugeManager.addGauge` and `removeGauge` (PR 7, commit 15ba5ab). [hermes-v2](https://github.com/Maia-DAO/hermes-v2/blob/main/src/gauges/factories/BaseV2GaugeManager.sol) still has that modifier, later hardcoded to a 1-week cycle. This reduction has no gauge manager and calls `ERC20Gauges` directly, so the same check is on those two functions. The flywheel is deployed after the gauge token, so `rewards` is bound once from the flywheel constructor instead of an immutable on the manager. The clock is `mockNow` and the cycle length is 1000 seconds, so the comparison uses `_now() / gaugeCycleLength` (the contest formula) rather than `1 weeks`. `gaugeCycle` is seeded from `mockNow` at construction, matching `FlywheelGaugeRewards`; `setNow(CYCLE)` is moved before that deploy so the seed is the cycle of the initial `addGauge`. CREATE order is unchanged. The Remediation note about writing the re-added weight against the previous cycle is not what Maia shipped; the weight write is left as it was.

**Verified with Foundry.** The patched copy is
[patch/src/test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.sol](patch/src/test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.sol);
[test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call_patch.sol](test/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call_patch.sol)
runs the same `Exploit` against it. From the registry folder:

```bash
cd 26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_readdedGauge_bricks_whale_rewards` (control, original code) | PASS: small allocation `33333333333333333333`, whale allocation `100000000000000000000`, `66666666666666666667` left after the small gauge, whale claim bricked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `RewardsNotQueued`; total weight stays `4e18`; flywheel and whale reward balances stay 0; `whaleBricked` is false |
| `test_patched_readdAfterQueuePaysBothGauges` (re-add after queue) | PASS: cycle 1 pays 25e18 and 75e18; cycle 2 pays the whale 100e18; add-before-queue reverts `RewardsNotQueued`; after queue the whale is paid 100e18 and the re-add gets 0 that cycle; cycle 4 pays 25e18 and 75e18 and the flywheel balance is 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed gauges. "Go to the fix" stops on the `RewardsNotQueued` check that rejects the re-add.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call_exp
forge test -vv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: test PASSES; logs show small alloc 33.3e18 + whale alloc 100e18 vs pool 100e18,
# 66.7e18 left after the small gauge, and the whale gauge's claim bricked.
```

> Note: the minter reward stream is reduced to a fixed per-cycle mint and cycle
> progression uses an injected settable clock (no cheatcodes); the gauge weight/cycle
> accounting and the reward queue/claim logic are verbatim, so the stale-total
> over-allocation and the frozen-gauge revert are faithful.

---

## Sources

- **AuditVault finding:** <https://github.com/Auditware/AuditVault/blob/main/findings/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.md>
- **Contest report:** <https://code4rena.com/reports/2023-05-maia>
- **Reduced source provenance:** `code-423n4/2023-05-maia@54a45beb1428d85999da3f721f923cbf36ee3d35` — `src/erc-20/ERC20Gauges.sol` (`_addGauge` L407-421, `_getStoredWeight` L92-94, `_writeGaugeWeight` L363-377, `calculateGaugeAllocation` L174-181) and `src/rewards/rewards/FlywheelGaugeRewards.sol` (`queueRewardsForCycle` L72-104, `_queueRewards` L169-197, `getAccruedRewards` L200-231)

*Reference: finding **#26047** [H-13] by **Voyvoda** in the [Code4rena Maia review (May 2023)](https://code4rena.com/reports/2023-05-maia) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26047-h-13-re-adding-a-deprecated-gauge-in-a-new-epoch-before-call.md)*
