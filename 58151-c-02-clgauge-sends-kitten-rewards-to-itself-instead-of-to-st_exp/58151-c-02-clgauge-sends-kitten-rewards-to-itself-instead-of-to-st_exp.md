# KittenSwap: CLGauge sends staking rewards to itself

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md -->

## Root cause

CLGauge._getReward derives the reward recipient from nfp.ownerOf(nfpTokenId), which after staking is the gauge itself; the KITTEN reward is self-transferred gauge->gauge, the staker receives 0 and 100% of rewards are stranded/lost

```solidity
        uint256 reward = rewards[nfpTokenId];
        address owner = nfp.ownerOf(nfpTokenId); // @> VULN (this line)
```

## Why it's exploitable here

CLGauge._getReward derives the reward recipient from nfp.ownerOf(nfpTokenId), which after staking is the gauge itself; the KITTEN reward is self-transferred gauge->gauge, the staker receives 0 and 100% of rewards are stranded/lost

## Attack path

```mermaid
flowchart TD
  S0["Setup: staker recorded on deposit"]
  S1["Setup: reward accrual bookkeeping"]
  S2["Setup: safe-transfer contract check"]
  S3["Setup: low-level transferFrom helper"]
  S4["Reward claim updates accounting"]
  H["CLGauge._getReward derives the reward recipient from nfp.own"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L135** — Setup: staker recorded on deposit: Setup: when a user stakes their NFP position the gauge records the real staker address in staker[nfpTokenId].
2. **L149** — Setup: reward accrual bookkeeping: Setup: reward accounting for the staked position is updated before any rewards are paid out.
3. **L153** — Setup: safe-transfer contract check: Setup: the Solidly-style safe-transfer helper first checks the token address actually holds contract code.
4. **L162** — Setup: low-level transferFrom helper: Setup: rewards are moved with a low-level transferFrom whose from/to addresses are supplied by the caller.
5. **L171** — Reward claim updates accounting: On _getReward the position's pending reward is finalized before the recipient address is resolved.
6. **L174** — Recipient read from NFP owner: Root cause: the reward recipient is nfp.ownerOf(nfpTokenId), but after staking the NFP owner is the gauge itself, not the staker.
7. **L179** — Reward self-transferred to gauge: KITTEN is transferred from the gauge to owner==gauge — a self-transfer — so the staker receives 0 and the whole reward is stranded.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Pay the claim to the recorded staker, not to the NFP's current owner.** `_getReward` takes the
recipient from `staker[nfpTokenId]`, the address the gauge records when the NFP is staked,
instead of `nfp.ownerOf(nfpTokenId)`. That one line is the whole change: the storage layout, the
interface and the approve + transferFrom payout are as before.

```diff
         uint256 reward = rewards[nfpTokenId];
-        address owner = nfp.ownerOf(nfpTokenId); // @> VULN: recipient derived from NFP ownership — after stake this is the CLGauge itself, so the reward is self-transferred and lost to the staker
+        address owner = staker[nfpTokenId]; // FIX: pay the recorded staker, not nfp.ownerOf (the gauge itself after staking)
 
         if (reward > 0) {
             delete rewards[nfpTokenId];
```

**Why it stops the exploit.** The loss comes from the recipient lookup: after `stake()` the gauge
owns the NFP, so `nfp.ownerOf` returns the gauge and the 1000 KITTEN payout is a gauge-to-gauge
self-transfer. With the fix the payout goes to the staker, who receives the full 1000 KITTEN, and
nothing stays in the gauge. The run's check that the staker received nothing
(`require(stakerReceived == 0, ...)`) reverts with `staker unexpectedly received reward`, the run
is rolled back and no loss is marked to the sink.

**Provenance.** Pashov Audit Group's recommendation for C-02: pay the actual staker rather than
deriving the recipient from NFP ownership, by passing the staker's address into `_getReward`. The
report lists a fixes-review commit in `Kittenswap/contracts`, but that repository is not public,
so the shipped code could not be checked. This PoC's gauge already records the depositor in
`staker[nfpTokenId]`, so the patch reads it at the line that resolved the recipient; that is the
recommendation's intent in one changed line. The recommendation also swaps the approve-to-self +
`transferFrom` payout for a plain `_safeTransfer`; that is not needed to fix this bug and is left
out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st.sol](patch/src/test/58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st.sol);
[test/58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st_patch.sol](test/58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_clgaugeSendsRewardToItself_strandsStakerRewards` (control, original code) | PASS: staker received 0, 1000 KITTEN stranded in the gauge, 1000 marked to the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `staker unexpectedly received reward`; 0 marked to the sink, nothing stranded; replayed step by step, the staker receives 1000 KITTEN |
| `test_patched_rewardsGoToEachStaker` (functionality) | PASS: two stakers are paid 100 and 200 KITTEN, a claim triggered by a third party still pays the staker, a second claim pays nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the line that now takes the recipient
from `staker[nfpTokenId]`.
