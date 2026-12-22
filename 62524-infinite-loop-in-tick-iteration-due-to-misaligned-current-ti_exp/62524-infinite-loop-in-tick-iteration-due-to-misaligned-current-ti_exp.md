# Uniswap Hooks: A currentTick misaligned to tickSpacing makes AntiSandwichHook's verbatim `tick != current

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti.md -->

## Root cause

A currentTick misaligned to tickSpacing makes AntiSandwichHook's verbatim `tick != currentTick` top-of-block snapshot loop step over the target and never terminate, so _beforeSwap reverts (OOG) even under a full 30M-gas block budget — every swap on the pool is permanently bricked (liveness DoS).

```solidity
    function runCheckpoint(int24 lastTick, int24 currentTick, int24 tickSpacing) external {
        int24 step = currentTick > lastTick ? tickSpacing : -tickSpacing;

        for (int24 tick = lastTick; tick != currentTick; tick += step) { // @> misaligned currentTick is stepped over: `tick != currentTick` never becomes false -> infinite loop -> OOG / int24-overflow revert on every swap
            // liquidity/fee update reduced to a trivial, side-effectful double;
            // the real V4 PoolManager reads are irrelevant to loop termination.
```

## Why it's exploitable here

A currentTick misaligned to tickSpacing makes AntiSandwichHook's verbatim `tick != currentTick` top-of-block snapshot loop step over the target and never terminate, so _beforeSwap reverts (OOG) even under a full 30M-gas block budget — every swap on the pool is permanently bricked (liveness DoS).

## Attack path

```mermaid
flowchart TD
  S0["Loop until tick equals currentTick"]
  S1["Count snapshot iterations"]
  S2["Blank line in loop body"]
  S3["Blank line in loop body"]
  S4["Blank line in loop body"]
  H["A currentTick misaligned to tickSpacing makes AntiSandwichHook's verba"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L69** — Loop until tick equals currentTick: Root-cause: the `tick != currentTick` condition steps by `tickSpacing`, so a misaligned `currentTick` is skipped over and never hit — infinite loop, OOG revert.
2. **L73** — Count snapshot iterations: Increments an iteration counter each pass; on a misaligned tick this never stops until the call runs out of gas.
3. **L78** — Blank line in loop body: Setup: blank line inside the top-of-block snapshot loop that fails to terminate on a misaligned tick.
4. **L79** — Blank line in loop body: Setup: blank line within the non-terminating snapshot loop region.
5. **L80** — Blank line in loop body: Setup: blank line inside the snapshot loop that never reaches its exit condition when `currentTick` is off-grid.
6. **L87** — Checkpoint entry with tick params: Setup: entry point taking `lastTick`, `currentTick`, and `tickSpacing`, which drives the top-of-block snapshot loop above.
7. **L88** — Pick loop direction: Chooses the step sign by comparing `currentTick` to `lastTick`; stepping by `tickSpacing` is what lets the loop overshoot a misaligned target.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A currentTick misaligned to tickSpacing makes AntiSandwichHook's verbatim `tick != currentTick` top-of-block snapshot loop step over the tar**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Walk the checkpoint ticks upward with a strict `<` bound.** `runCheckpoint` splits on
direction and always iterates upward, from the lower of `lastTick` and `currentTick` while
`tick <` the higher one, instead of stepping toward `currentTick` until `tick != currentTick`
is false. Only this function changes: the storage layout, the interface, the per-tick record and
the `AntiSandwichHookFixed` contract already in the file are as before. This is the fix
OpenZeppelin shipped ([uniswap-hooks PR #80, commit 5e42129](https://github.com/OpenZeppelin/uniswap-hooks/commit/5e4212978e55eb5507a639034b69328e8f017774)).

```diff
     function runCheckpoint(int24 lastTick, int24 currentTick, int24 tickSpacing) external {
-        int24 step = currentTick > lastTick ? tickSpacing : -tickSpacing;
-
-        for (int24 tick = lastTick; tick != currentTick; tick += step) { // @> misaligned currentTick is stepped over: `tick != currentTick` never becomes false -> infinite loop -> OOG / int24-overflow revert on every swap
-            // liquidity/fee update reduced to a trivial, side-effectful double;
-            // the real V4 PoolManager reads are irrelevant to loop termination.
-            tickTouched[tick] = uint256(uint24(tick));
-            iterations++;
+        // FIX (OZ PR #80, 5e42129): walk upward in one direction with a strict `<` bound,
+        // so the loop ends even when currentTick is not a multiple of tickSpacing.
+        if (currentTick < lastTick) {
+            for (int24 tick = currentTick; tick < lastTick; tick += tickSpacing) {
+                // liquidity/fee update reduced to a trivial, side-effectful double;
+                // the real V4 PoolManager reads are irrelevant to loop termination.
+                tickTouched[tick] = uint256(uint24(tick));
+                iterations++;
+            }
+        } else {
+            for (int24 tick = lastTick; tick < currentTick; tick += tickSpacing) { // FIX: `tick < currentTick` exits once tick reaches or passes currentTick, on-grid or not
+                // liquidity/fee update reduced to a trivial, side-effectful double;
+                // the real V4 PoolManager reads are irrelevant to loop termination.
+                tickTouched[tick] = uint256(uint24(tick));
+                iterations++;
+            }
         }
     }
```

**Why it stops the exploit.** The DoS needs a walk that steps over an off-grid `currentTick`:
from 0 toward 5 in steps of 10, `tick != 5` is true for every visited tick, so the original
loop runs until the 30M gas budget is gone. With the strict bound the walk records tick 0, moves
to 10, sees `10 < 5` is false and returns after one iteration (about 50k gas in the forge test).
The run's check that the misaligned checkpoint reverted (`require(misalignedReverted, ...)`)
then fails with `misaligned checkpoint unexpectedly terminated`, the run is rolled back and the
sink holds 0 LOCKED-POOL.

**Provenance.** OpenZeppelin's audit recommended computing the step from the direction and the
tick difference; the team shipped a different change in PR #80: split on direction and iterate
upward with `<`. The patch applies that loop shape verbatim to the PoC's reduced
`runCheckpoint` (`key.tickSpacing` is the `tickSpacing` parameter, the `getTickInfo` reads stay
the PoC's per-tick record). The commit also caches `lastTick` before `slot0` is overwritten; the
reduced function takes `lastTick` as a parameter, so that part has no counterpart here. As the
team noted, a very large tick difference with a small spacing can still make the loop long, but
it always ends.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti.sol](patch/src/test/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti.sol);
[test/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti_patch.sol](test/62524-infinite-loop-in-tick-iteration-due-to-misaligned-current-ti_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_misalignedTick_bricksSwapCheckpoint` (control, original code) | PASS: the misaligned checkpoint (0 to 5, spacing 10) reverts with a 30M gas budget; 1 LOCKED-POOL marked at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `misaligned checkpoint unexpectedly terminated`; 0 LOCKED-POOL at the sink; the same checkpoint completes after 1 tick using 49,718 gas |
| `test_patched_checkpointWalksTickRange` (functionality) | PASS: 0 to 20 walks ticks 0 and 10; 0 to 1005 walks 101 ticks and stops at 1000; 0 to -20 walks -20 and -10; 0 to -5 walks -5; an unchanged tick walks none |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed hook. "Go to the fix" stops on the loop whose strict `<` bound ends the walk.
