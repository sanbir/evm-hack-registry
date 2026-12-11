# KittenSwap: ExternalBribe.earned skips one epoch of rewards

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md -->

## Root cause

ExternalBribe.earned accumulates each checkpoint's epoch reward one loop iteration late (reward += prevRewards.balance fires at the START of the next iteration), but the loop bound is `i <= _endIndex - 1` instead of `i <= _endIndex`, so the reward computed for the checkpoint at index _endIndex-1 is NEVER added and the post-loop block only handles _endIndex. One full epoch of a voter's bribe rewards is silently skipped on every call, and since earned() is the sole accounting source those rewards are permanently unclaimable. A voter (tokenId 1) with equal ve weight across three identically-bribed epochs (100e18 each) has earned() report 100e18 vs a correct loop's 200e18 — exactly one epoch (100e18) lost — while 300e18 of real bribe tokens sit stranded in the ExternalBribe.

```solidity
        if (_endIndex > 0) {
            for (uint i = _startIndex; i <= _endIndex - 1; i++) { // @> VULN (this line)
```

## Why it's exploitable here

ExternalBribe.earned accumulates each checkpoint's epoch reward one loop iteration late (reward += prevRewards.balance fires at the START of the next iteration), but the loop bound is `i <= _endIndex - 1` instead of `i <= _endIndex`, so the reward computed for the checkpoint at index _endIndex-1 is NEVER added and the post-loop block only handles _endIndex. One full epoch of a voter's bribe rewards is silently skipped on every call, and since earned() is the sole accounting source those rewards are permanently unclaimable. A voter (tokenId 1) with equal ve weight across three identically-bribed epochs (100e18 each) has earned() report 100e18 vs a correct loop's 200e18 — exactly one epoch (100e18) lost — while 300e18 of real bribe tokens sit stranded in the ExternalBribe.

## Attack path

```mermaid
flowchart TD
  S0["Setup: per-token vote checkpoints"]
  S1["Setup: checkpoint binary search"]
  S2["Setup: epoch-start helper"]
  S3["Reward loop stops one epoch short"]
  S4["Deferred reward carried forward"]
  H["ExternalBribe.earned accumulates each checkpoint's epoch rew"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L96** — Setup: per-token vote checkpoints: Setup: the bribe stores each voter's ve-weight checkpoints across epochs.
2. **L131** — Setup: checkpoint binary search: Setup: getPriorBalanceIndex binary-searches the checkpoint that applies at a given epoch.
3. **L166** — Setup: epoch-start helper: Setup: _bribeStart snaps a timestamp to its bribe-epoch boundary.
4. **L192** — Reward loop stops one epoch short: Root cause: the loop bound is _endIndex - 1, and since each reward is added at the start of the NEXT iteration, checkpoint _endIndex-1 is never counted.
5. **L202** — Deferred reward carried forward: Each iteration defers the prior epoch's reward, so the final in-range epoch's reward is dropped when the loop exits early.
6. **L237** — Corrected loop quantifies the loss: A byte-identical earnedFixed using i <= _endIndex returns 200e18 where the buggy earned returns 100e18 — exactly one epoch lost.
7. **L269** — One epoch left unclaimable: Because earned() is the sole accounting source, the skipped 100e18 epoch is permanently unclaimable while real tokens sit in the bribe.

## Fix

**Run the earned() reward loop through the last checkpoint.** The loop bound in
`ExternalBribe.earned` changes from `i <= _endIndex - 1` to `i <= _endIndex`. That is the only
change: the storage layout, the interface, the post-loop block for `_endIndex` and the
`earnedFixed` reference are as before.

```diff
         if (_endIndex > 0) {
-            for (uint i = _startIndex; i <= _endIndex - 1; i++) { // @> VULN: bound is `_endIndex - 1`; the reward computed for checkpoint `_endIndex - 1` is never added, so one full epoch is skipped (should be `i <= _endIndex`)
+            for (uint i = _startIndex; i <= _endIndex; i++) { // FIX: run through `_endIndex`, so the deferred reward of checkpoint `_endIndex - 1` is added in the last iteration
                 _prev._prevTs = checkpoints[tokenId][i].timestamp;
                 _prev._prevBal = checkpoints[tokenId][i].balanceOf;
                 uint _nextEpochStart = _bribeStart(_prev._prevTs);
```

**Why it stops the exploit.** The loop adds each epoch's reward one iteration after it computes
it. With the old bound, the reward computed for checkpoint `_endIndex - 1` was never added, and
the post-loop block only pays the epoch of checkpoint `_endIndex`. With the new bound the loop
runs once more, and that extra iteration adds the deferred reward. It only computes the reward
for `_endIndex` without adding it, so the post-loop block still pays that epoch exactly once.
In the PoC (tokenId 1 holds 1e18 of a 1e18 supply in three epochs bribed with 100e18 each, and
epoch 3 is not over yet), `earned()` now returns 200e18 instead of 100e18, equal to the
reference `earnedFixed()`. The run's check that `earned()` falls short
(`require(buggyEarned < correctEarned)`) reverts with `no shortfall in earned()`, the run is
rolled back, and the sink holds 0 KITTEN.

**Provenance.** Pashov Audit Group's recommendation for H-03 in the
[KittenSwap security review](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md):
change the loop to include `_endIndex`. The report lists a fixes-review commit, but the
KittenSwap contracts repository is not public, and the voting contracts now deployed on HyperEVM
are not verified, so the code KittenSwap shipped could not be checked. The patch is the
recommended one-line bound change, the same loop as the PoC's own `earnedFixed` reference.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58154-h-03-externalbribeearned-skips-rewards-before-the-last-token.sol](patch/src/test/58154-h-03-externalbribeearned-skips-rewards-before-the-last-token.sol);
[test/58154-h-03-externalbribeearned-skips-rewards-before-the-last-token_patch.sol](test/58154-h-03-externalbribeearned-skips-rewards-before-the-last-token_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_earnedSkipsMiddleEpoch` (control, original code) | PASS: `earned()` 100e18 vs correct 200e18, 100e18 skipped, 300e18 of bribes in the contract |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `no shortfall in earned()`; 0 KITTEN marked at the sink; on the same state `earned()` returns 200e18 = `earnedFixed()` |
| `test_patched_earnedCountsEveryFinishedEpochOnce` (functionality) | PASS: one checkpoint pays 0 before its epoch ends and 100e18 after; three finished epochs pay 300e18; a quarter of supply over two epochs pays 50e18; two checkpoints in one epoch pay that epoch once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed bribe. "Go to the fix" stops on the loop bound inside the `earned()`
call.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58154-h-03-externalbribeearned-skips-rewards-before-the-last-token_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
