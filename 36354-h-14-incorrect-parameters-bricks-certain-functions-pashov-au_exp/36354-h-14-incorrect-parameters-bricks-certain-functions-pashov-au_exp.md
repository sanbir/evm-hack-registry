# Lucidly: incorrect parameters brick certain functions

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md -->

## Root cause

Pool.setWeightBands and setRamp declare their array parameters as fixed-length uint256[MAX_NUM_TOKENS] calldata with MAX_NUM_TOKENS=32, so the ABI forces the caller to pass exactly 32 elements. But both functions loop for (t=0; t<MAX_NUM_TOKENS; t++) with the guard if (t >= _numTokens) revert Pool__IndexOutOfBounds();, so for any pool with fewer than 32 tokens (the normal case, here _numTokens=3) a valid 32-length call always reverts at t==3. The caller can neither pass a short array (type-rejected) nor a full 32-length array (loop reverts) -> both admin setters are permanently bricked: weight bands and the amplification ramp can never be configured. Driver deploys a 3-token pool, calls both setters with fully-populated valid 32-length arrays, proves each reverts with Pool__IndexOutOfBounds, and mints 2e18 (the 2 permanently-unusable functions) to SINK 0x..D00d on a BRICKED marker token.

```solidity
// Synthetic, self-contained reproduction of Lucidly finding 36354 (H-14):
// "Incorrect parameters bricks certain functions".
//
// Real audited source (the vulnerable parameter list + the reverting loop are
// reproduced VERBATIM, the primary vulnerable line is marked @> VULN):
```

## Why it's exploitable here

Pool.setWeightBands and setRamp declare their array parameters as fixed-length uint256[MAX_NUM_TOKENS] calldata with MAX_NUM_TOKENS=32, so the ABI forces the caller to pass exactly 32 elements. But both functions loop for (t=0; t<MAX_NUM_TOKENS; t++) with the guard if (t >= _numTokens) revert Pool__IndexOutOfBounds();, so for any pool with fewer than 32 tokens (the normal case, here _numTokens=3) a valid 32-length call always reverts at t==3. The caller can neither pass a short array (type-rejected) nor a full 32-length array (loop reverts) -> both admin setters are permanently bricked: weight bands and the amplification ramp can never be configured. Driver deploys a 3-token pool, calls both setters with fully-populated valid 32-length arrays, proves each reverts with Pool__IndexOutOfBounds, and mints 2e18 (the 2 permanently-unusable functions) to SINK 0x..D00d on a BRICKED marker token.

## Attack path

```mermaid
flowchart TD
  S0["Per-token ramp weight storage"]
  S1["Fixed-size 32-element array parameter"]
  S2["setRamp repeats the same defect"]
  S3["Enter setRamp with 32-length call"]
  S4["Global ramp fields written then reverted"]
  H["Pool.setWeightBands and setRamp declare their array paramete"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L76** — Per-token ramp weight storage: Setup: rampWeight is the per-token slot the ramp setter is meant to populate, one entry for each active pool token.
2. **L90** — Fixed-size 32-element array parameter: Root cause: setWeightBands declares its arrays as fixed-length uint256[32] calldata, forcing 32 args while the loop reverts once t == _numTokens.
3. **L105** — setRamp repeats the same defect: setRamp declares the identical fixed-length uint256[32] calldata weights_ parameter, so it is bricked by the very same forced-length mismatch.
4. **L108** — Enter setRamp with 32-length call: A fully-populated 32-element array, the only shape the fixed-size params accept, enters setRamp and starts writing the global ramp fields.
5. **L111** — Global ramp fields written then reverted: rampStart = start_ executes, but the per-token loop that follows reverts at t == _numTokens (3), rolling this write and the whole call back.
6. **L129** — Valid 32-length call still reverts: Both setters are called with valid 32-length arrays on a normal 3-token pool, yet each reverts with Pool__IndexOutOfBounds at t == 3.
7. **L132** — Both admin setters permanently bricked: Neither setWeightBands nor setRamp can ever succeed for a sub-32-token pool; the 2 permanently-unusable functions are recorded as the harm.

## Fix

**Take dynamic arrays in setWeightBands and setRamp and loop over the array passed.** The array
parameters of `setWeightBands` and `setRamp` become `uint256[] calldata`, as Pashov recommended,
and each loop runs over the array the caller passed instead of all `MAX_NUM_TOKENS` (32) slots.
The `Pool__IndexOutOfBounds` guard stays, so more entries than the pool has tokens are still
rejected. Storage layout and the rest of the contract are unchanged; the only interface change is
the two setters' parameter types, which is the fix itself. The patched copy's comments around
`Pool` are rewritten in place to describe the fix (line numbers unchanged).

```diff
     function setWeightBands(
-        uint256[MAX_NUM_TOKENS] calldata tokens_, // @> VULN: fixed-size (=32) array param forces 32 args; loop below then reverts at t==_numTokens -> function is unusable
-        uint256[MAX_NUM_TOKENS] calldata lower_,
-        uint256[MAX_NUM_TOKENS] calldata upper_
+        uint256[] calldata tokens_, // FIX: dynamic arrays: the caller passes one entry per token it configures, not a forced 32
+        uint256[] calldata lower_,
+        uint256[] calldata upper_
     ) external {
-        for (uint256 t = 0; t < MAX_NUM_TOKENS; t++) {
+        for (uint256 t = 0; t < tokens_.length; t++) {
             if (t >= _numTokens) revert Pool__IndexOutOfBounds();
             weightBand[tokens_[t]] = WeightBand({lower: lower_[t], upper: upper_[t]});
         }
     }
 
     function setRamp(
         uint256 amplification_,
-        uint256[MAX_NUM_TOKENS] calldata weights_, // @> VULN: fixed-size (=32) array param forces 32 args; loop below reverts at t==_numTokens
+        uint256[] calldata weights_, // FIX: dynamic array: one weight per pool token, not a forced 32
         uint256 duration_,
         uint256 start_
     ) external {
         amplification = amplification_;
         rampDuration = duration_;
         rampStart = start_;
-        for (uint256 t = 0; t < MAX_NUM_TOKENS; t++) {
+        for (uint256 t = 0; t < weights_.length; t++) {
             if (t >= _numTokens) revert Pool__IndexOutOfBounds();
             rampWeight[t] = weights_[t];
         }
     }
```

The patched copy of the PoC's `Exploit` still sends the same fixed-size calldata (same selectors,
same 32-element arrays). It goes through a two-function interface `IPoolV1` declared at the end of
the file, because the patched `Pool` no longer declares those functions:

```diff
-        try pool.setWeightBands(full, full, full) {
+        try IPoolV1(address(pool)).setWeightBands(full, full, full) {
```

(and the same change for the `setRamp` call).

**Why it stops the exploit.** On the original code the only call shape the setters accept, 32
entries, runs the loop to `t == 3` on a 3-token pool and reverts with `Pool__IndexOutOfBounds`, so
both setters can never succeed and the PoC records 2 bricked functions (2 BRICKED to SINK). With the
fix, the admin passes one entry per token and the call succeeds: the functionality tests set the
bands and the ramp of a 3-token pool. Replaying the PoC's 32-slot call against the patched `Pool`
finds no function for that selector, so it fails with empty data instead of
`Pool__IndexOutOfBounds`. `run()` then stops on its own check ("setWeightBands reverted for the
wrong reason"): no brick is reproduced and SINK gets 0 BRICKED.

**Provenance.** The audit recommendation of Pashov Audit Group's
[Lucidly security review](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md)
(H-14): remove the size requirement from the parameters (`uint256[] calldata`). The report lists a
fixes review commit (`lucidlyfi/lucidly-core-v1` `f36389e`), but that repository is private, so the
change Lucidly shipped could not be checked. The recommendation's signature change alone does not
unbrick this code: the loops would still run to `MAX_NUM_TOKENS`, and with fewer entries than 32
they would revert at `t == _numTokens` (or read past the array). The patch therefore also bounds
each loop by the length of the array passed, as the yETH pool the report compares Lucidly's `Pool`
with does ([`set_weight_bands`](https://github.com/yearn/yETH/blob/main/contracts/Pool.vy) takes
`DynArray` parameters and stops at `len(_assets)`). That loop bound is ours.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au.sol](patch/src/test/36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au.sol);
[test/36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au_patch.sol](test/36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au_patch.sol)
runs the same `Exploit` against it and checks the setters work.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_incorrectParams_bricksSetters` (control, original code) | PASS: both setters revert with `Pool__IndexOutOfBounds` on a 3-token pool; 2 bricked functions, 2 BRICKED at SINK |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with "setWeightBands reverted for the wrong reason"; nothing recorded, 0 BRICKED at SINK |
| `test_patched_setWeightBandsConfiguresPool` | PASS: 3 entries set the bands of all 3 tokens; a 1-entry call updates a single token |
| `test_patched_setRampConfiguresPool` | PASS: amplification 1e18, duration 7 days, start and the 3 weights (0.5/0.3/0.2e18) are stored |
| `test_patched_oversizedArraysStillRejected` | PASS: 4 entries on a 3-token pool still revert with `Pool__IndexOutOfBounds` for both setters |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `Pool`. "Go to the fix" stops on `contract Pool`: its setters now take
`uint256[] calldata` (lines 90 and 105), so the 32-slot call matches no function and the `Pool`
dispatcher reverts with empty data before any setter code runs.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 36354-h-14-incorrect-parameters-bricks-certain-functions-pashov-au_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
