# H-1: notifyUnsubscribe gas underestimation leaves phantom gauge liquidity

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri.md -->
<!-- date: 2025-09 -->

| Field | Value |
|-------|-------|
| Protocol | BMX Deli Swap |
| Severity | high |
| Source | AuditVault / https://github.com/sherlock-audit/2025-09-bmx-deli-swap-judging |
| Harm | Uniswap unsubscribes while Deli gauge keeps full position liquidity (phantom dilution) |

## TL;DR

Uniswap unsubscribes while Deli gauge keeps full position liquidity (phantom dilution)

## Vulnerable code

See the synthetic reproduction in `test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri.sol` — the blamed line is marked `// @> VULN`.

## Root cause

Faithful reduction of the AuditVault finding. The vulnerable line is preserved so the Playground locator points at the real bug, not scaffolding.

## Attack walkthrough

1. Deploy the reduced protocol pieces via the `Exploit` constructor.
2. `run()` performs the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant T as Target
    A->>V: trigger vulnerable path
    V->>V: @> VULN line executes
    V->>T: harm materializes
    A->>A: assert harm
```

## Impact

Uniswap unsubscribes while Deli gauge keeps full position liquidity (phantom dilution)

## Fix

**Forfeit rewards on unsubscribe instead of syncing and accruing them.** The gauge's unsubscribe
path keeps only the liquidity and position cleanup; the multi-day reward walk that made
`notifyUnsubscribe` heavier than the Notifier's 300k stipend is removed, and the position's unclaimed
rewards are forfeited. Storage layout, the interface and `subscribe()` are unchanged. This is the fix
Deli shipped for this finding ([PR #30, "forfeit rewards in daily gauge for unsubscribe gas limit"](https://github.com/useboardwalk/deli-swap-contracts/pull/30),
commit [d27a0c7](https://github.com/useboardwalk/deli-swap-contracts/commit/d27a0c77bf7c728a20a3650e3cf06472876668a1)).

```diff
-    /// @notice Heavy cleanup standing in for DailyEpochGauge multi-day integration.
+    /// @notice Unsubscribe cleanup: removes the position's liquidity without syncing or accruing rewards.
     function unsubscribeHeavy(uint256 tokenId) external {
         require(subscribed[tokenId], "not sub");
         bytes32 pid = positionPool[tokenId];
         uint256 liq = positionLiquidity[tokenId];
 
-        uint256 acc;
-        for (uint256 d = 0; d < DAYS; d++) {
-            unchecked {
-                acc += dayBucket[tokenId][d];
-            }
-            dayBucket[tokenId][d] = 0;
-            // extra hashing work to push gas well past 300k even when slots are warm
-            bytes32 h = keccak256(abi.encode(tokenId, d, acc));
-            unchecked {
-                acc += uint256(h);
-            }
-            h = keccak256(abi.encode(acc, d, pid));
-            for (uint256 i = 0; i < INCENTIVES; i++) {
-                unchecked {
-                    acc += incentiveBucket[tokenId][i];
-                }
-                incentiveBucket[tokenId][i] = uint256(h);
-                h = keccak256(abi.encode(i, acc, d));
-                unchecked {
-                    acc += uint256(h);
-                }
-            }
-        }
-        require(acc != 0 || acc == 0, "touch");
-
+        // FIX (Deli PR #30): no multi-day sync / accrue / claim on unsubscribe. Unclaimed rewards are
+        // forfeited and only the liquidity and position state are removed, so the cost stays far below
+        // the Notifier's 300k unsubscribeGasLimit and the try/catch never swallows an out-of-gas.
         poolLiquidity[pid] -= liq;
         positionLiquidity[tokenId] = 0;
         subscribed[tokenId] = false;
```

**Why it stops the exploit.** The attack needs `notifyUnsubscribe` to cost more than the
`(300,000 * 63) / 64` gas the Notifier forwards, so the call runs out of gas inside its `try/catch`
while `PositionManager.unsubscribe` still clears the subscription. On the original code the full
notify costs about 1.33M gas (Foundry trace) and the capped call for token 3 runs out of gas, leaving
its 1e22 liquidity in the gauge. On the patched gauge the same cleanup is a handful of storage writes
(the adapter measures 21,505 gas for the gauge call in the patch test), so the exploit's own precondition
`require(used > 300_000, "notify must exceed 300k gas stipend")` reverts, and a force-unsubscribe
through the 300k-capped path now removes the position from the gauge: no phantom liquidity is left.

**Provenance.** Deli's fix (branch `fix-27`, Sherlock issue #27) dropped the pool sync, the reward
accrual and the claim from `DailyEpochGauge.notifyUnsubscribeWithContext` and stopped the adapter
fetching the owner and current tick for unsubscribe. In this reduction the 80-day by 8-incentive walk
in `unsubscribeHeavy()` stands for that sync/accrue/claim work, so the patch removes it; the
adapter here fetches no extra context, so it needs no change. The audit had recommended a deferred
`pendingUnsubscribe` flag with the heavy cleanup done in a later call; the patch follows the shipped
fix instead. The patched file also rewords the comment on the Notifier's unchanged `try/catch` line
(it drops the `@> VULN` marker); that is a comment-only change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri.sol](patch/src/test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri.sol);
[test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri_patch.sol](test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: notify costs about 1.33M gas; after the capped unsubscribe the gauge still books token 3's 1e22 liquidity |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `notify must exceed 300k gas stipend`; the adapter measures 21,505 gas for the gauge cleanup; a capped force-unsubscribe leaves gauge pool liquidity at 0 |
| `test_patched_subscribeAndUnsubscribeStillWork` (gauge still works) | PASS: two positions subscribe (12e21 booked); unsubscribing one removes exactly its 5e21; re-subscribing works |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gauge. "Go to the fix" stops in the gauge's `unsubscribeHeavy()` frame
under the adapter's `notifyUnsubscribe`, which now only removes the liquidity and position state. The
exploit creates the gauge at run time and the Playground has no source map for it, so that frame shows
as bytecode only; the changed lines are in "View the fix".

## Taxonomy

- severity/high
- sector/dex
- platform/auditvault

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri.md
- Original report: https://github.com/sherlock-audit/2025-09-bmx-deli-swap-judging
- Reduced from: sherlock-audit/2025-09-bmx-deli-swap (PositionManagerAdapter/Notifier gas path)
