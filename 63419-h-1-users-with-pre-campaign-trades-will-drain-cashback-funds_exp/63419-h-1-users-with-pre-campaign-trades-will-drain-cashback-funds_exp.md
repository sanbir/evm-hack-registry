# Super DCA: Cashback elapsed-time not clamped to campaign start

> **Vulnerability classes:** vuln/theft · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds.md -->

## Root cause

timeElapsed = currentTime - trade.startTime is not clamped to the campaign's start, so a trade opened before the campaign claims retroactive cashback for pre-campaign epochs, draining the pool (50 of 60 USDC) that a correctly-clamped contract would owe as 0.

```solidity
    uint256 currentTime = block.timestamp;
    if (currentTime <= trade.startTime) return (0, 0);

    uint256 timeElapsed = currentTime - trade.startTime; // @> no clamp to cashbackClaim.startTime: counts pre-campaign time as completed epochs
    completedEpochs = timeElapsed / cashbackClaim.duration;
    incompleteEpochTime = timeElapsed % cashbackClaim.duration;
```

## Why it's exploitable here

A trade created 5.5 epochs BEFORE the campaign start claims retroactive cashback for 5 completed epochs (50 USDC, 6-dp) — all predating the campaign — draining the USDC cashback pool from 60 to 10 USDC; a correctly-clamped contract owes 0, so all 50 USDC is theft that the attacker EOA receives.

## Attack path

```mermaid
flowchart TD
  S0["Internal safeTransfer helper"]
  S1["Cashback contract declaration"]
  S2["Read trade cashback status"]
  S3["Compute pending cashback"]
  S4["Elapsed from trade start, unclamped"]
  H["timeElapsed = currentTime - trade.startTime is not clamped to the camp"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L45** — Internal safeTransfer helper: Setup: internal ERC20 transfer helper used to pay cashback out of the USDC pool.
2. **L192** — Cashback contract declaration: Setup: the `SuperDCACashback` contract that pays trade-based cashback per completed epoch.
3. **L267** — Read trade cashback status: View reporting a trade's owed/pending cashback — the figure that decides how much the attacker can claim.
4. **L294** — Compute pending cashback: Calls the calculator that turns elapsed time into owed cashback — the amount inflated by counting pre-campaign epochs.
5. **L347** — Elapsed from trade start, unclamped: Root cause: elapsed time is measured from the trade's own `startTime` and never clamped to campaign start, so pre-campaign epochs earn cashback.
6. **L356** — Cast flow rate to uint: Converts the signed DCA flow rate to unsigned; multiplied by the inflated elapsed time to size the payout.
7. **L425** — Fetch trade with early start: Loads the trade from the external trade contract, carrying the pre-campaign `startTime` the elapsed-time bug trusts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A trade created 5.5 epochs BEFORE the campaign start claims retroactive cashback for 5 completed epochs (50 USDC, 6-dp) — all predating the campaign — draining the USDC cashback pool from 60 to 10 USDC; a correctly-clamped contract owes 0, so all 50 USDC is theft that the attacker EOA receives.**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Count cashback epochs from the campaign start, not the trade start.** `_calculateEpochData`
measures elapsed time from `max(trade.startTime, cashbackClaim.startTime)`, computed by a new
internal helper `_effectiveStartTime`. The end-time cap in `_calculateCompletedEpochsCashback`,
which also measured from the trade's own start, uses the same clamp. Storage layout and the
external interface are unchanged; the helper sits at the end of the contract so the other lines
keep their numbers.

```diff
     uint256 currentTime = block.timestamp;
-    if (currentTime <= trade.startTime) return (0, 0);
-
-    uint256 timeElapsed = currentTime - trade.startTime; // @> no clamp to cashbackClaim.startTime: counts pre-campaign time as completed epochs
+    uint256 effectiveStart = _effectiveStartTime(trade); // FIX: max(trade.startTime, cashbackClaim.startTime)
+    if (currentTime <= effectiveStart) return (0, 0);
+    uint256 timeElapsed = currentTime - effectiveStart; // FIX: pre-campaign time is never counted
     completedEpochs = timeElapsed / cashbackClaim.duration;
     incompleteEpochTime = timeElapsed % cashbackClaim.duration;
   }
@@
     if (trade.endTime > 0) {
-      uint256 tradeDuration = trade.endTime - trade.startTime;
+      uint256 tradeDuration = trade.endTime > _effectiveStartTime(trade) ? trade.endTime - _effectiveStartTime(trade) : 0; // FIX: same clamp for the end-time cap
       // Integer division intentionally truncates any partial epoch.
@@
+
+  /// @notice FIX: cashback accrues from the later of the trade start and the campaign start
+  /// @param trade The trade data
+  /// @return start The time from which the trade earns cashback
+  function _effectiveStartTime(ISuperDCATrade.Trade memory trade) internal view returns (uint256 start) {
+    start = trade.startTime;
+    if (start < cashbackClaim.startTime) start = cashbackClaim.startTime;
   }
 }
```

**Why it stops the exploit.** The attacker's trade started 5.5 epochs ago and the campaign 0.5
epoch ago. The vulnerable code counted 5 completed epochs from the trade start and paid 50 of the
pool's 60 USDC. With the fix the elapsed time starts at the campaign start: half an epoch, 0
completed epochs, so `claimable` is 0 and `claimAllCashback` reverts with `NotClaimable`. The
whole run is rolled back: the pool keeps its 60 USDC and the attacker receives nothing. Without
the second clamp, a pre-campaign trade that ended early in the campaign would still be paid for
campaign epochs after its end, because its cap counted the pre-campaign time.

**Provenance.** The finding's root-cause list names the fix: compute `timeElapsed` from
`max(trade.startTime, cashbackClaim.startTime)`
([Sherlock issue #71](https://github.com/sherlock-audit/2025-09-super-dca-judging/issues/71)).
Sherlock records the issue as fixed in Super-DCA-Tech/super-dca-cashback PR #24, but that
repository is not public, so the shipped code could not be compared. The patch follows the
recommendation and extends the same clamp to the end-time cap. The finding also lists the
constructor and `_isTradeValid` as places that never look at `cashbackClaim.startTime`; rejecting
pre-campaign trades outright is not needed once their pre-campaign time no longer counts.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds.sol](patch/src/test/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds.sol);
[test/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds_patch.sol](test/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_preCampaignTradeDrainsCashback` (control, original code) | PASS: 50 USDC claimed for 5 pre-campaign epochs, pool drained from 60 to 10 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotClaimable`; replayed step by step, claimable 0, pending 5 USDC (the 0.5 epoch since the campaign start), pool keeps 60 USDC, attacker 0 |
| `test_patched_campaignEpochsStillPay` (functionality) | PASS: a trade opened at the campaign start claims 20 USDC after 2.5 epochs and 10 more after the next epoch; a trade opened 10 epochs earlier gets the same 20 USDC, not 120 |
| `test_patched_endedTradesCappedAtCampaignTime` (functionality) | PASS: a pre-campaign trade that ended 1.5 epochs into the campaign gets 10 USDC; one that ended before the campaign gets nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the elapsed-time line, which now
counts from the campaign start.
