# Bearcave — L2 never learns about new sleepers, so 3 prizes stick

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/missing-check · vuln/dos/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr_exp.sol](test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr.md -->
<!-- date: 2023-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **N = 3** prize NFTs, worth **300 PRIZE**, cannot be woken |
| **Protocol** | Bearcave `HibernationDen` |
| **Vulnerable code** | `wakeSleeper` stops at `party.sleepoors.length` |
| **Bug class** | `addToParty` updates L1 and never messages L2 |
| **Finding** | Pashov Audit Group — BearCave, 1 June 2023 · C-01 · id 20609 |
| **Report** | [2023-06-01-BearCave](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-06-01-BearCave.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr.md) |
| **Status** | Reproduced on one chain as the L2 den. No second chain. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`addToParty` pushes new sleeper ids on L1 and does not send a message that would push them on L2. `wakeSleeper` on L2 reverts once `numUsed` equals the stale `sleepoors.length`.

The L2 party was synced with **7** sleepers. Three more prize NFTs are held by the den. After the 7 are paid, the 8th wake reverts `PartyAlreadyWoke`. **N = 3** NFTs stay owned by the den and **300 PRIZE** stays with them.

Mirroring the three ids onto the L2 array lets all **10** wakes succeed and pays **1,000 PRIZE**.

## The vulnerable code

```solidity
function wakeSleeper(uint256 bundleId_) external {
    Party storage party = parties[bundleId_];
    // @> VULN: L2 length was never updated, so numUsed == length bricks the rest
    if (party.numUsed == party.sleepoors.length) revert PartyAlreadyWoke(bundleId_);
    uint256 id = party.sleepoors[party.numUsed];
    party.numUsed += 1;
    // pay the prize and move the NFT
}
```

The report quotes that exact check. `addToParty` on L1 only does `sleepoors.push`.

## Root cause

The L2 length is a copy of the party. `addToParty` changes the L1 copy and does not change the L2 copy. Every later calculation that trusts `party.sleepoors.length` on L2, including the "already woke" guard, is short by the sleepers that were added after the last message.

## Preconditions

- L2 was synced when the party had 7 sleepers.
- Three more prize NFTs are in the den's custody, each with 100 PRIZE.
- `addToParty` has recorded those three ids on L1 only.

## Attack walkthrough

1. Seed L2 with ids 1 through 7.
2. Mint ids 8, 9 and 10 to the L2 den and fund 1,000 PRIZE.
3. Call `addToParty` on L1 with those three ids. L1 length becomes 3. L2 length stays 7.
4. `wakeSleeper` succeeds 7 times and pays 700 PRIZE.
5. The 8th call reverts. Ids 8, 9 and 10 are still owned by the den. 300 PRIZE is left.

Control: `mirror` pushes the same three ids onto L2. Ten wakes pay 1,000 PRIZE and the den's balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["L1 addToParty pushes 3 ids"] --> B["No message is sent to L2"]
  B --> C["L2 sleepoors.length stays 7"]
  C --> D["Seven wakes pay 700 PRIZE"]
  D --> E["numUsed equals the stale length"]
  E --> F["8th wake reverts and N = 3 prizes stay"]
```

## Impact

The three late sleepers cannot be claimed. **300 PRIZE** and the three NFTs remain in the den. Every sleeper added after the last L2 sync is stuck the same way.

## Remediation

`addToParty` must send the cross-chain message that pushes the same ids into `party.sleepoors` on L2 before anyone relies on that length.

## Fix

**Message the new sleeper ids onto the L2 party.** `addToParty` still pushes the ids on L1, then calls `syncSleepers` so the same ids are appended to `party.sleepoors` on L2. `wakeSleeper`'s length check is unchanged. `L1Den` gains `l2` and `bundleId` after `sleepoors`; `L2Den`'s storage layout is unchanged, and `addToParty`'s arguments are unchanged. `L2DenFixed.mirror` is left as it was.

```diff
 contract L1Den {
     uint256[] public sleepoors;
+    L2Den public l2;
+    uint256 public bundleId;

-    /// Audited addToParty pushes on L1 and does not message L2.
+    /// One-time portal destination. This model has no second chain.
+    function bindL2(L2Den l2_, uint256 bundleId_) external {
+        require(address(l2) == address(0) && address(l2_) != address(0), "bind");
+        l2 = l2_;
+        bundleId = bundleId_;
+    }
+
+    /// addToParty pushes on L1 and messages the same ids onto L2.
     function addToParty(uint256[] calldata ids) external {
+        require(address(l2) != address(0), "l2");
         uint256 n = ids.length;
         for (uint256 i = 0; i < n; i++) {
             sleepoors.push(ids[i]);
         }
+        l2.syncSleepers(bundleId, ids);
     }
 }

+    /// L2 side of the addToParty message: append the same sleeper ids.
+    function syncSleepers(uint256 bundleId, uint256[] calldata ids) external {
+        Party storage party = parties[bundleId];
+        uint256 n = ids.length;
+        for (uint256 i = 0; i < n; i++) {
+            party.sleepoors.push(ids[i]);
+        }
+    }

         l2 = new L2Den(prize, nft);
+        l1.bindL2(l2, BUNDLE);
```

**Why it stops the exploit.** `Exploit.run` still calls `addToParty` with ids 8, 9 and 10. That call now appends them on L2, so `sleeperCount` is 10 rather than 7. The run then requires the length to still be 7 and reverts with `l2 stale`. The revert rolls the run back: the den's PRIZE balance is 0 and the claimer is paid 0, so the 300 PRIZE is not left stuck. Called directly, the same 7 seeded sleepers plus the 3 messaged ids all wake: `numUsed` is 10, the den's balance is 0, and the caller receives 1,000 PRIZE. Ids 8, 9 and 10 leave the den.

**Provenance.** This is the message [Pashov C-01](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-06-01-BearCave.md) asks for: send the new sleepers to `party.sleepoors` on L2. The published `HibernationDen.addToParty` in [0xHoneyJar/honeyjar-contracts-v2](https://github.com/0xHoneyJar/honeyjar-contracts-v2/blob/9c20a8ddb651b7a9f55b592a48ab7e8732df1db5/src/HibernationDen.sol) (commit `9c20a8dd`, PR 12, 17 July 2023) still only pushes on the chain it is called on. Its comment says a cross-chain add must also add an empty sleeper on the other chain, and `script/06_AddToParty.s.sol` broadcasts that manual zero-sleeper call. That is an operator step, not a message from `addToParty`. This PoC is one chain and has no portal, so `bindL2` stands in for `setPortal`. The patched `Exploit` constructor calls it once, after the same four creates, and `addToParty` then calls `syncSleepers`. `addToParty` reverts with `l2` until that destination is set, so the L1 push cannot commit alone. `syncSleepers` is not restricted to a caller; this model has no portal role, and the patch adds no caller denylist.

**Verified with Foundry.** The patched copy is
[patch/src/test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr.sol](patch/src/test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr.sol);
[test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr_patch.sol](test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr_patch.sol)
runs the same `Exploit.run` against it.

```bash
cd 20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_three_prizes_stay_stuck_on_l2` (control, original code) | PASS: L1 length 3, L2 length 7, 7 wakes pay 700 PRIZE, the 8th reverts, 3 NFTs and 300 PRIZE stay in the den |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `l2 stale`; den PRIZE is 0 and the claimer is paid 0 |
| `test_patched_addedSleepersWake` (functionality) | PASS: L2 length 10, `numUsed` 10, den balance 0, caller receives 1000 PRIZE, ids 8–10 leave the den |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed dens. "Go to the fix" stops on the `party.sleepoors.push` inside `syncSleepers`.

## Sources

- [AuditVault finding 20609](https://github.com/Auditware/AuditVault/blob/main/findings/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr.md)
- [Pashov BearCave review, 1 June 2023](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-06-01-BearCave.md)
- Quoted check from that report. The L2 den in this file is the local model of `HibernationDen.wakeSleeper`. The Honey Jar contracts lived in `0xHoneyJar/honeyjar-contracts`.

### Taxonomy

- `vuln/logic/state-update` · `vuln/logic/missing-check` · `vuln/dos/frozen-funds`
