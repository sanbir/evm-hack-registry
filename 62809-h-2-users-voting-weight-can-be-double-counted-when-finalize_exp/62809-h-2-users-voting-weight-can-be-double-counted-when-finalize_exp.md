# BMX: An attacker with two addresses in different finalizeEpoch tally batches unstakes 1000e18 s

> **Vulnerability classes:** vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize.md -->

## Root cause

An attacker with two addresses in different finalizeEpoch tally batches unstakes 1000e18 sbfBMX from an already-tallied address and restakes it to a not-yet-tallied one, so the same balance is counted twice — a voting option's weight is inflated to 2000e18 (2x the real 1000e18 stake), crediting 1000e18 phantom vote weight to the attacker's chosen option.

```solidity
            if (userVoteWeight[ep][voterAddr] > 0) continue;

            //@audit current balance is used for voterAddr
            uint256 bal = SBF_BMX.balanceOf(voterAddr); // @> live balance read at tally time — enables cross-batch double-count
            if (bal == 0) {
                // queue for removal instead of removing now
```

## Why it's exploitable here

An attacker with two addresses in different finalizeEpoch tally batches unstakes 1000e18 sbfBMX from an already-tallied address and restakes it to a not-yet-tallied one, so the same balance is counted twice — a voting option's weight is inflated to 2000e18 (2x the real 1000e18 stake), crediting 1000e18 phantom vote weight to the attacker's chosen option.

## Attack path

```mermaid
flowchart TD
  S0["Load epoch tally state"]
  S1["Batch through voter list"]
  S2["Read live balance during tally"]
  S3["Credit balance to option"]
  S4["Mark tally finished"]
  H["An attacker with two addresses in different finalizeEpoch tally batche"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L84** — Load epoch tally state: Loads the epoch's tally storage that accumulates each option's vote weight.
2. **L86** — Batch through voter list: Iterates voters in bounded batches — the multi-transaction tally that makes the double-count possible.
3. **L97** — Read live balance during tally: Root cause: reads a voter's live staked `balanceOf` mid-tally, so an attacker can move the same balance to an untallied address and have it counted twice.
4. **L103** — Credit balance to option: Adds that read balance to the voter's chosen option's accumulated weight.
5. **L108** — Mark tally finished: Flags the epoch tally complete once the cursor has processed every voter in the list.
6. **L119** — Pending removals list: Setup: loads the epoch's pending voter-removals list.
7. **L157** — Per-option weight storage: Setup: the mapping that stores accumulated vote weight per option.

## Fix

**Tally every batch of an epoch from one sbfBMX balance snapshot.** The first `finalizeEpoch`
batch of an epoch takes a balance snapshot, and `_tallyAutoVotes` reads each auto-voter's weight
with `balanceOfAt(voter, tallySnapshot[ep])` instead of the live `balanceOf`. To support this, the
PoC's sbfBMX double (`MiniToken`) records ERC20Snapshot-style balances: an account's balance is
saved the first time it changes after a snapshot. `Voter` gains one mapping, appended after its
existing state; its existing functions keep their signatures.

```diff
 interface ISbfBMX {
     function balanceOf(address account) external view returns (uint256);
+    function snapshot() external returns (uint256 id); // FIX: freeze every balance at this point
+    function balanceOfAt(address account, uint256 id) external view returns (uint256); // FIX: balance at snapshot `id`
 }
 ...
     /// @dev Alice unstakes from `from` and restakes to `to` (same sbfBMX balance).
     function move(address from, address to, uint256 amount) external {
+        _updateSnapshot(from); // FIX
+        _updateSnapshot(to); // FIX
         balanceOf[from] -= amount;
         balanceOf[to] += amount;
+    }
+
+    // FIX: balance snapshots (ERC20Snapshot-style). A balance is recorded the first
+    // time it changes after a snapshot, so later stake moves cannot change it.
+    uint256 public currentSnapshotId;
+    mapping(address => uint256[]) internal snapshotIds;
+    mapping(address => uint256[]) internal snapshotValues;
+
+    function snapshot() external returns (uint256 id) {
+        id = ++currentSnapshotId;
+    }
+
+    function balanceOfAt(address account, uint256 id) external view returns (uint256) {
+        require(id > 0 && id <= currentSnapshotId, "nonexistent snapshot");
+        uint256[] storage ids = snapshotIds[account];
+        // first recorded id >= `id`: the balance held when that snapshot was taken
+        uint256 lo = 0;
+        uint256 hi = ids.length;
+        while (lo < hi) {
+            uint256 mid = (lo + hi) / 2;
+            if (ids[mid] < id) lo = mid + 1;
+            else hi = mid;
+        }
+        if (lo == ids.length) return balanceOf[account]; // unchanged since the snapshot
+        return snapshotValues[account][lo];
+    }
+
+    function _updateSnapshot(address account) internal {
+        uint256 id = currentSnapshotId;
+        if (id == 0) return;
+        uint256[] storage ids = snapshotIds[account];
+        if (ids.length == 0 || ids[ids.length - 1] < id) {
+            ids.push(id);
+            snapshotValues[account].push(balanceOf[account]);
+        }
     }
 }
 ...
     mapping(uint256 => address[]) internal pendingRemovals;
+    mapping(uint256 => uint256) public tallySnapshot; // FIX: sbfBMX snapshot id the epoch is tallied at
 ...
-    /// @dev Processes up to `maxBatch` auto-voters for `ep`, adding live balances to option weights.
+    /// @dev Processes up to `maxBatch` auto-voters for `ep`, adding snapshot balances to option weights.
     function _tallyAutoVotes(uint256 ep, uint256 maxBatch) internal returns (bool finished) {
         EpochData storage e = epochInfo[ep];
+        if (tallySnapshot[ep] == 0) tallySnapshot[ep] = SBF_BMX.snapshot(); // FIX: freeze balances on the first batch
         uint256 processed;
 ...
-            //@audit current balance is used for voterAddr
-            uint256 bal = SBF_BMX.balanceOf(voterAddr); // @> live balance read at tally time — enables cross-batch double-count
+            // FIX: every batch reads the balance frozen when the tally started, not the live one
+            uint256 bal = SBF_BMX.balanceOfAt(voterAddr, tallySnapshot[ep]);
             if (bal == 0) {
```

`mint` and `transfer` get the same `_updateSnapshot` calls as `move` (see `patch/fix.diff`).

**Why it stops the exploit.** The attack needs batch 2 to see the 1000e18 sbfBMX that was
already counted for `VOTER_A` in batch 1, now sitting on `VOTER_B`. With the fix, batch 1 takes the
snapshot before the move, so batch 2 reads `VOTER_B` at 0: it is queued for removal and adds
nothing. Option 0 ends at 1000e18 instead of 2000e18, the PoC's own
`require(buggyOptionWeight == 2 * STAKE, "buggy did not double-count")` reverts, and no phantom
vote weight is recorded.

**Provenance.** The finding recommends either restricting sbfBMX staking while
`finalizationInProgress`, or tallying from a balance snapshot. BMX took the first option
operationally: in the public
[deli-swap-contracts](https://github.com/useboardwalk/deli-swap-contracts) repository
`_tallyAutoVotes` still reads live balances, `finalizationInProgress` was made public (commit
`fede7e3`), and the `Voter` docs state that staking must be disabled in the external RewardRouter
during finalization batches (commit `b4bd1be`). That pause is outside the audited code, so this
patch applies the recommendation's snapshot option. The recommendation's sketch (reuse a voter's
`userVoteWeight` from an earlier epoch) would still compare balances recorded at different times;
the patch snapshots every sbfBMX balance once, when the epoch's first batch runs.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize.sol](patch/src/test/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize.sol);
[test/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize_patch.sol](test/62809-h-2-users-voting-weight-can-be-double-counted-when-finalize_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_votingWeightDoubleCountedAcrossBatches` (control, original code) | PASS: option weight 2000e18 for a 1000e18 stake, 1000e18 phantom weight at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy did not double-count`; driven step by step, option 0 ends at 1000e18, `VOTER_B` counted at 0 |
| `test_patched_batchedTallyCountsHonestVoters` (functionality) | PASS: three voters over two batches give 1300e18 / 500e18; stake added mid-finalization counts from the next epoch (1900e18 / 600e18) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on batch 2's snapshot read of `VOTER_B`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62809-h-2-users-voting-weight-can-be-double-counted-when-finalize_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An attacker with two addresses in different finalizeEpoch tally batches unstakes 1000e18 sbfBMX from an already-tallied address and restakes**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
