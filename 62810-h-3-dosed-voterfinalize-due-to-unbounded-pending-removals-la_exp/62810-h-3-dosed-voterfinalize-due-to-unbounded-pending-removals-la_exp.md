# BMX — pending removals make finalize run out of gas

> **Vulnerability classes:** vuln/dos/unbounded-loop

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la.md -->
<!-- date: 2025-09 -->

## Key info

| | |
|---|---|
| **Protocol** | BMX Deli Swap |
| **Finding** | Sherlock H-3, AuditVault 62810 |
| **Vulnerable code** | `Voter._processPendingRemovals` |
| **Harm** | finalize runs out of gas. 100e18 of rewards stays on the voter. The payee receives 0. |
| **Chain** | local synthetic |

## TL;DR

`finalize` distributes rewards only after `_processPendingRemovals`. That helper copies `pendingRemovals[ep]` and walks every entry. It takes no batch argument. Three auto-voters are queued. Each removal rewrites a checkpoint page. A 1.2M gas stipend enters the walk and returns `OutOfGas` before `_distribute`. The 100e18 minted onto the voter stays there. The control takes `batch = 3`, finishes the same three accounts, and pays 100e18 to the payee.

## The vulnerable code

```solidity
function _processPendingRemovals(uint256 ep) internal {
    address[] memory toRemove = pendingRemovals[ep];
    // @> VULN: no batch argument. The whole pending list is walked here.
    for (uint256 i = 0; i < toRemove.length; i++) {
        address addr = toRemove[i];
        uint256 idx = autoIndex[addr];
        if (idx > 0) {
            _removeAutoVoter(addr, idx - 1);
        }
    }
    delete pendingRemovals[ep];
}
```

The fix passes a batch size and stops after that many removals so finalize can still pay.

## Root cause

The rest of finalize is batched. This loop is not. Its cost grows with the pending list, and the reward transfer sits after the loop. The list here is three addresses so the playground stays small. The inner call still dies inside the walk.

## Preconditions

Three auto-voters are enrolled and pushed onto `pendingRemovals`. The voter holds 100e18. finalize is called with 1.2M gas. One block. No warp.

## Attack walkthrough

1. Three addresses are enrolled. `pendingCount` is 3.
2. 100e18 is minted onto the voter.
3. `finalize` is called with a 1.2M gas stipend.
4. The loop starts with no batch bound and runs out of gas on the checkpoint writes.
5. The inner call reverts. `distributed` is 0. The payee balance is 0. The voter still holds 100e18.

## Diagrams

```mermaid
flowchart TD
    A["Three auto-voters are pending and the voter holds 100e18"] --> B["finalize is called with 1.2M gas"]
    B --> C["VULN: the removal loop has no batch argument"]
    C --> D["The walk returns OutOfGas before distribute"]
    D --> E["100e18 stays on the voter and the payee receives 0"]
```

## Impact

Epoch rewards are not paid. 100e18 remains on the voter. The payee receives 0. The batched control pays that 100e18.

## Remediation

Pass a batch size into `_processPendingRemovals` and distribute after the bounded pass.

## Fix

**Process pending removals in bounded batches and pay only after the last batch.**
`_processPendingRemovals` takes a batch bound and resumes from a per-epoch `pendingRemovalCursor`.
`finalize` returns before `_distribute` until the cursor reaches the end of the pending list. The
cursor mapping is appended after the last state variable; no other state, function or interface
changes. This is the fix BMX merged for the finding
([PR #32](https://github.com/useboardwalk/deli-swap-contracts/pull/32), commit
[213b31d](https://github.com/useboardwalk/deli-swap-contracts/commit/213b31df1a579d2f657a2be4ceb31c5e3e7758e1)).

```diff
     uint256 public distributed;
+    mapping(uint256 => uint256) public pendingRemovalCursor; // FIX: where the next call resumes
+    // FIX: removals per finalize call. The real finalize(ep, maxBatch) takes this from the admin.
+    uint256 public constant MAX_BATCH = 1;
 
     function finalize() external {
-        _processPendingRemovals(EPOCH);
+        if (!_processPendingRemovals(EPOCH, MAX_BATCH)) return; // FIX: pay only after the last batch
         _distribute();
     }
 
-    function _processPendingRemovals(uint256 ep) internal {
-        address[] memory toRemove = pendingRemovals[ep];
-        // @> VULN: no batch argument. The whole pending list is walked here.
-        for (uint256 i = 0; i < toRemove.length; i++) {
-            address addr = toRemove[i];
+    function _processPendingRemovals(uint256 ep, uint256 maxToProcess) internal returns (bool allProcessed) {
+        address[] storage toRemove = pendingRemovals[ep];
+        uint256 cursor = pendingRemovalCursor[ep];
+        uint256 processed = 0;
+        uint256 len = toRemove.length;
+        // FIX: at most maxToProcess removals per call. The cursor resumes the walk on the next call.
+        while (processed < maxToProcess && cursor < len) {
+            address addr = toRemove[cursor];
             uint256 idx = autoIndex[addr];
             if (idx > 0) {
                 _removeAutoVoter(addr, idx - 1);
             }
-            // Each removal rewrites a checkpoint page. Three pages do not fit
-            // in FINALIZE_GAS, so this unbatched walk runs out of gas.
+            // Each removal rewrites a checkpoint page. One page fits in
+            // FINALIZE_GAS; the rest wait for the next finalize call.
             for (uint256 k = 0; k < 40; k++) {
-                cleared[address(uint160(1 + i * 64 + k))] = k + 1;
+                cleared[address(uint160(1 + cursor * 64 + k))] = k + 1;
             }
+            unchecked {
+                cursor++;
+                processed++;
+            }
         }
-        delete pendingRemovals[ep];
+        pendingRemovalCursor[ep] = cursor;
+
+        if (cursor >= len) {
+            delete pendingRemovals[ep];
+            delete pendingRemovalCursor[ep];
+            return true;
+        }
+        return false;
     }
```

**Why it stops the exploit.** The attack needs one `finalize` call to walk all three pending
removals inside a 1.2M gas stipend. With the fix the call removes one address, saves the cursor
at 1 and returns without paying, using about 1M gas. The call succeeds, so the exploit's own
`require(finalized == false, "finalize did not revert")` reverts and the whole run is rolled back.
The rewards are not stranded: with the same three removals, three `finalize` calls of 1.2M gas
each succeed (998,142, 970,283 and 988,356 gas used) and the third pays the payee 100e18.

**Provenance.** BMX's commit makes `_processPendingRemovals(ep, maxToProcess)` walk from a
`pendingRemovalCursor` and reports finalization finished only when the cursor reaches the end; the
real `finalize(ep, maxBatch)` passes the batch budget left after tallying auto-votes. This model's
`finalize()` has no `maxBatch` argument, so the patch fixes the per-call budget as the constant
`MAX_BATCH = 1` and keeps the model's checkpoint writes, indexed by the cursor. Note that the later
contest-fix merge ([PR #33](https://github.com/useboardwalk/deli-swap-contracts/pull/33)) carries a
revert of commit 213b31d, and the repository's current `main` has the unbatched loop again.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la.sol](patch/src/test/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la.sol);
[test/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la_patch.sol](test/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_finalize_reverts_and_rewards_stick` (control, original code) | PASS: finalize runs out of gas, 100e18 stuck on the voter, payee 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `finalize did not revert`; nothing stuck, no pending removals left |
| `test_patched_boundedFinalizeCallsPayTheRewards` (functionality) | PASS: three 1.2M-gas finalize calls succeed; the payee receives 100e18, all three auto-voters removed |
| `test_patched_finalizeWithNoPendingPaysAtOnce` (functionality) | PASS: with nothing pending, one finalize call pays 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Voter. "Go to the fix" stops on the loop condition that ends the walk
after one removal.

## How to reproduce

```bash
cd 62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la.md
- Sherlock contest: https://audits.sherlock.xyz/contests/1154
- Quoted function: `Voter._processPendingRemovals` in the finding, from `deli-swap-contracts/src/Voter.sol`.
