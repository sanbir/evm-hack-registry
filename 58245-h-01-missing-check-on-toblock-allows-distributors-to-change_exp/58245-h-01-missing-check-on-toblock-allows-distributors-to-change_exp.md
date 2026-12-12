# Subsquid: missing toBlock check enables repeated reward distribution

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md -->

## Root cause

commit() validates toBlock < block.number but never toBlock >= fromBlock, so a malicious distributor commits a degenerate range [fromBlock=1, toBlock=0]; distribute() then runs lastBlockRewarded = toBlock = 0, pinning the sequential guard (lastBlockRewarded == 0 || fromBlock == lastBlockRewarded+1) permanently open. The SAME block range can therefore be distributed repeatedly, re-crediting _claimable for the distributor's own worker each time; two identical [1,0] distributions double the worker's entitlement to 2000e18 (1000e18 stolen beyond the single legitimate payout) which is claimed out of the shared 5000e18 SQD reward reserve. Unbounded in principle (any number of re-rewards).

```solidity
        require(currentDistributor() == msg.sender, "Not a distributor");
        require(toBlock < block.number, "Future block"); // @> VULN (this line)
```

## Why it's exploitable here

commit() validates toBlock < block.number but never toBlock >= fromBlock, so a malicious distributor commits a degenerate range [fromBlock=1, toBlock=0]; distribute() then runs lastBlockRewarded = toBlock = 0, pinning the sequential guard (lastBlockRewarded == 0 || fromBlock == lastBlockRewarded+1) permanently open. The SAME block range can therefore be distributed repeatedly, re-crediting _claimable for the distributor's own worker each time; two identical [1,0] distributions double the worker's entitlement to 2000e18 (1000e18 stolen beyond the single legitimate payout) which is claimed out of the shared 5000e18 SQD reward reserve. Unbounded in principle (any number of re-rewards).

## Attack path

```mermaid
flowchart TD
  S0["Setup: current distributor selector"]
  S1["Setup: commit length validation"]
  S2["Only future-block bound is checked"]
  S3["distribute pins lastBlockRewarded to 0"]
  S4["Same range re-credits worker"]
  H["commit() validates toBlock < block.number but never toBlock "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L118** — Setup: current distributor selector: Setup: only the round-robin current distributor is allowed to commit reward ranges.
2. **L172** — Setup: commit length validation: Setup: commit checks the recipients and staker-reward arrays are the same length.
3. **L175** — Only future-block bound is checked: Root cause: commit checks toBlock < block.number but never toBlock >= fromBlock, so a degenerate range like [1, 0] is accepted.
4. **L193** — distribute pins lastBlockRewarded to 0: distribute sets lastBlockRewarded = toBlock = 0, so the sequential guard (==0 || fromBlock==last+1) stays permanently open.
5. **L202** — Same range re-credits worker: Each replay of the identical [1,0] range adds workerRewards again, doubling the distributor's own worker entitlement.
6. **L219** — Inflated entitlement claimed: The worker claims the doubled _claimable from the shared SQD reserve, stealing 1000e18 beyond the single legitimate payout.

## Fix

**Reject reward commits whose block span is inverted or ends at block 0.** `commit()` gets two new
checks right after the array-length checks, before anything is stored or distributed:
`require(toBlock >= fromBlock, "toBlock before fromBlock")`, the line Subsquid shipped
([commit 4bcd8ee](https://github.com/subsquid/subsquid-network-contracts/commit/4bcd8ee2f8de17d0877bba876574309fcaf227e1),
the fixes-review commit of the Pashov report), and `require(toBlock > 0, "Zero toBlock")`, our
hardening (see Provenance). The `@> VULN` marker comment on the next line is dropped; nothing else
changes (storage layout, interface, `distribute()`).

```diff
     ) external whenNotPaused {
         require(recipients.length == workerRewards.length, "Recipients and worker amounts length mismatch");
         require(recipients.length == _stakerRewards.length, "Recipients and staker amounts length mismatch");
+        require(toBlock >= fromBlock, "toBlock before fromBlock"); // FIX: reject inverted spans such as [1, 0]
+        require(toBlock > 0, "Zero toBlock"); // FIX: lastBlockRewarded must never return to its 0 sentinel (span [0, 0])
 
         require(currentDistributor() == msg.sender, "Not a distributor");
-        require(toBlock < block.number, "Future block"); // @> VULN: missing `require(toBlock >= fromBlock)` — toBlock may be < fromBlock (even 0), so distribute() sets lastBlockRewarded = toBlock = 0 and re-opens the sequential guard, letting the same range be rewarded repeatedly
+        require(toBlock < block.number, "Future block");
         bytes32 commitment = keccak256(msg.data[4:]);
```

**Why it stops the exploit.** The attack depends on `distribute()` storing `lastBlockRewarded = toBlock = 0`,
which keeps the sequential guard (`lastBlockRewarded == 0 || fromBlock == lastBlockRewarded + 1`) open so
the span [1, 0] can be paid twice. With the fix the first commit of [1, 0] reverts with
`toBlock before fromBlock` before `distribute()` runs, so `run()` rolls back: worker 42 is credited
nothing, `lastBlockRewarded` stays 0, the attacker receives 0 SQD and the shared reserve keeps all
5000 SQD (on the original code the attacker claims 2000 SQD for a single 1000 SQD reward). Together
the two checks mean every accepted span ends at a block that is at least its start and above 0. So
the first distribution moves `lastBlockRewarded` off 0, every later one must start at
`lastBlockRewarded + 1` and moves it strictly forward, and no span can be rewarded twice.

**Provenance.** Pashov recommended `require(toBlock > fromBlock, "Invalid block span")` in `commit()`
or `distribute()`. Subsquid shipped `require(toBlock >= fromBlock, "toBlock before fromBlock")` in
`commit()`, which also accepts a valid one-block span (`fromBlock == toBlock`); the patch copies that
line verbatim at the same position. That line alone does not remove the root cause: the span [0, 0]
passes `0 >= 0` and `distribute()` sets `lastBlockRewarded` back to 0. Until the first distribution
with a non-zero `toBlock`, a distributor can commit [0, 0] again and again, changing only the
`stakerRewards` value to get a fresh commitment hash. The `Commitment already exists` check that the
same Subsquid commit added only compares hashes, so it does not stop this. On the PoC's contract with
only the shipped line, five [0, 0] commits credit worker 42 with 5000 SQD and drain the whole reserve.
The patch therefore adds `require(toBlock > 0, "Zero toBlock")` (our own addition). Pashov's strict
`>` would also close [0, 0] but rejects valid one-block spans.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58245-h-01-missing-check-on-toblock-allows-distributors-to-change.sol](patch/src/test/58245-h-01-missing-check-on-toblock-allows-distributors-to-change.sol);
[test/58245-h-01-missing-check-on-toblock-allows-distributors-to-change_patch.sol](test/58245-h-01-missing-check-on-toblock-allows-distributors-to-change_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58245-h-01-missing-check-on-toblock-allows-distributors-to-change_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_missingToBlockCheck_doubleRewardsSameEpoch` (control, original code) | PASS: span [1, 0] rewarded twice, claimable 2000 SQD, attacker claims 2000 SQD from the reserve |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `toBlock before fromBlock`; claimable 0, reserve keeps 5000 SQD, attacker gets 0 |
| `test_patched_zeroSpanReplayRefused` (the [0, 0] variant) | PASS: five [0, 0] commits with different `stakerRewards` all revert with `Zero toBlock`; claimable 0, reserve keeps 5000 SQD; an honest first span [0, 5] is paid once (reserve 4000 SQD after the claim) |
| `test_patched_sequentialDistributionsStillWork` (functionality) | PASS: spans [1, 10], [11, 20] and the one-block span [21, 21] are each paid once (3000 SQD claimed); an inverted span and a replay of [1, 10] are refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the new span check in `commit()`,
which reverts on the attacker's first commit.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58245-h-01-missing-check-on-toblock-allows-distributors-to-change_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
