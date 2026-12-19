# Wildcat: the last lender in a closed-market batch cannot withdraw

> **Vulnerability classes:** `vuln/arithmetic/rounding` · `vuln/logic/incorrect-state-transition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Laurence's withdrawal reverts. About 3 ETH stays in the market and his scaled balance is already 0 |
| **Vulnerable contract** | `Market.executeWithdrawal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | batch payout uses a total that later queues still change |

## TL;DR

On a closed market, withdrawals execute before every lender has joined the batch. `executeWithdrawal` pays `mulDiv(normalizedAmountPaid, scaledAmount, scaledTotalAmount)` against the live totals. Alice queues 100 scaled units, worth 300 ETH at the 3x scale factor, and withdraws all 300 while she is the only member. Bob then queues two 1-wei withdrawals. Each rounds up to 1 scaled unit and reserves only 1 wei. Laurence queues 1 ETH of scaled balance, worth 3 ETH. His payout is 2 wei short of the unclaimed balance, so the subtraction reverts. He receives 0. The market still holds 3 ETH minus 3 wei.

## The vulnerable code

```solidity
uint128 newTotalWithdrawn = uint128(
    MathUtils.mulDiv(normalizedAmountPaid, scaledQueued[lender], scaledTotalAmount)
); // @> VULN: the batch is still open, so this share uses a total later rounding will shrink
normalizedUnclaimedWithdrawals -= owed;
```

The Wildcat fix stopped new requests from joining a batch that can already be executed.

## Root cause

The pro-rata formula is only safe once `scaledTotalAmount` is frozen. Closure was supposed to be that moment. It instead makes execution legal while `queueWithdrawal` can still round new scaled units into the same batch. Alice's earlier payout is larger than her final share, and the missing wei lands on the last `-=`.

## Preconditions

- Scale factor is 3x RAY, so one scaled unit of Alice's size normalizes to 3 units of asset.
- The market holds 300 ETH for Alice, 3 ETH for Laurence, and 5 wei for Bob's rounded queues.
- The market is closed before Alice executes and before the others queue.

## Attack walkthrough

1. Alice queues her full 100 ETH-scaled balance. The batch reserves 300 ETH.
2. The market closes. Alice executes and receives 300 ETH.
3. Bob queues 1 wei twice. Each adds 1 scaled unit and 1 wei of normalized assets.
4. Bob and Laurence queue the rest of their balances into the same batch.
5. Bob's payout of 8 wei fits. Laurence is owed `2999999999999999999` wei and the unclaimed balance is 2 wei lower.
6. His execution reverts. His token balance stays 0. His scaled balance was burned when he queued.

## Diagrams

```mermaid
flowchart TD
    A["Alice queues 300 ETH and the market closes"] --> B["She executes while she is the only batch member"]
    B --> C["VULN mulDiv pays her the full normalizedAmountPaid"]
    C --> D["Bob's 1-wei queues round a scaled unit up"]
    D --> E["Laurence queues 3 ETH into the same batch"]
    E --> F["His payout is 2 wei short and the withdrawal reverts"]
```

## Impact

Laurence cannot withdraw. The assets that back his burned scaled balance remain in the market. The same ordering is what the Code4rena PoC shows after interest has accrued and the market is closed: the last execution reverts because `normalizedUnclaimedWithdrawals` is short.

## Remediation

On close, freeze the pending batch so later `queueWithdrawal` calls open a new batch. Do not pay a batch with `mulDiv` until its `scaledTotalAmount` can no longer change.

## Fix

**Freeze the batch on close so later queues open a new one.** `closeMarket` sets `batchFrozen`, which is this model's `pendingWithdrawalExpiry = 0`. The batch that was open at close keeps the totals it already has, and `executeWithdrawal` still pays that batch with `mulDiv`. A later `queueWithdrawal` accrues a new batch. A closed market's batch duration is 0, so that batch stays pending until `block.timestamp` moves past the timestamp it opened at. Storage already on `Market` is unchanged; the new batch fields are appended. `queueWithdrawal`, `queueFullWithdrawal` and `executeWithdrawal` keep their signatures. This is the fix Wildcat shipped ([v2-protocol@b25e528](https://github.com/wildcat-finance/v2-protocol/commit/b25e528420617504f1ae6393b4be281a967c3e41)).

```diff
     function closeMarket() external {
         closed = true;
+        // Wildcat b25e528: pendingWithdrawalExpiry = 0, so this batch can be
+        // executed and later queueWithdrawal calls cannot join it.
+        batchFrozen = true;
     }

     function _queue(address lender, uint256 scaled, uint256 normalized) internal {
+        if (batchFrozen) return _queueFresh(lender, scaled, normalized);
         scaledQueued[lender] += scaled;
         normalizedAmountPaid += normalized;
         scaledTotalAmount += scaled;
         normalizedUnclaimedWithdrawals += normalized;
     }

     function executeWithdrawal(address lender) external returns (uint256) {
         require(closed, "open");
+        if (scaledQueued[lender] == 0) return _payFresh(lender);
         uint128 newTotalWithdrawn = uint128(
             MathUtils.mulDiv(normalizedAmountPaid, scaledQueued[lender], scaledTotalAmount)
-        ); // @> VULN: the batch is still open, so this share uses a total later rounding will shrink
+        ); // frozen at close: later queues no longer change this total
         uint256 owed = uint256(newTotalWithdrawn) - normalizedWithdrawn[lender];
-        require(owed > 0, "zero owed");
+        if (owed == 0) return _payFresh(lender);
         normalizedWithdrawn[lender] = newTotalWithdrawn;
         normalizedUnclaimedWithdrawals -= owed;
         asset.transfer(lender, owed);
         return owed;
     }

+    function _payFresh(address lender) internal returns (uint256) {
+        _roll();
+        uint256 n = lenderBatches[lender].length;
+        for (uint256 i; i < n; i++) {
+            uint256 id = lenderBatches[lender][i];
+            if (id == pendingId || batchQueued[id][lender] == 0) continue;
+            uint256 newTotal = MathUtils.mulDiv(batchPaid[id], batchQueued[id][lender], batchScaled[id]);
+            if (newTotal == batchWithdrawn[id][lender]) continue;
+            uint256 owed = newTotal - batchWithdrawn[id][lender];
+            batchWithdrawn[id][lender] = newTotal;
+            batchUnclaimed[id] -= owed;
+            asset.transfer(lender, owed);
+            return owed;
+        }
+        if (n != 0 && lenderBatches[lender][n - 1] == pendingId) revert("not expired");
+        revert("zero owed");
+    }
```

**Why it stops the exploit.** `Exploit.run` still closes the market and pays Alice 300 ETH from the frozen batch, then Bob queues 1 wei twice. Those queues open a new batch at the current timestamp. Bob's `executeWithdrawal` in that same timestamp reverts with `not expired`, and `run()` reverts with it. The market's balance stays 0 and Laurence's scaled balance is not left burned. Once the timestamp moves, that new batch can be paid from its own totals: Bob receives 8 wei, Laurence receives `2999999999999999996` wei (3 ETH minus 4 wei), and 1 wei of rounding dust stays in the market.

**Provenance.** Wildcat fixed Code4rena H-01 with the M-01 change in [b25e528](https://github.com/wildcat-finance/v2-protocol/commit/b25e528420617504f1ae6393b4be281a967c3e41): `closeMarket` clears `pendingWithdrawalExpiry`, and `_executeWithdrawal` reverts while `expiry == pendingWithdrawalExpiry`. A closed market opens the next batch with duration 0, and `hasPendingExpiredBatch` is `expiry < block.timestamp`. The finding's sample mitigation, `addNormalizedUnclaimedRewards`, tops up `normalizedUnclaimedWithdrawals` after the shortfall. The patch follows the commit. This model stores one set of accumulators rather than a batch per expiry, so later batches are keyed by an id and the commit's empty `expiry + 1` batch (it stops two batches sharing a timestamp key) is not used. `mulDiv` is the same formula.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last.sol](patch/src/test/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last.sol);
[test/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last_patch.sol](test/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_last_lender_cannot_withdraw` (control, original code) | PASS: Alice receives 300 ETH, Bob receives 8 wei, Laurence's withdrawal reverts, 3 ETH minus 3 wei stays in the market, his scaled balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not expired`; the market balance stays 0 and Laurence's balance stays 0 |
| `test_patched_fullBatchBeforeClosePaysEveryone` (queue, then close) | PASS: the frozen batch pays 300 ETH, 3 ETH and 3 ETH, and the market ends at 0 |
| `test_patched_laterQueueDoesNotShrinkEarlierBatch` (post-close batch) | PASS: Alice still receives 300 ETH; Bob and Laurence revert with `not expired` in that timestamp; one second later Bob receives 8 wei and Laurence receives 3 ETH minus 4 wei, with 1 wei of dust left |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed market. "Go to the fix" stops on the `not expired` revert for Bob's post-close batch.

## How to reproduce

```bash
cd 41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41701-h-01-user-could-withdraw-more-than-supposed-to-forcing-last.md
- Code4rena issue 64: https://github.com/code-423n4/2024-08-wildcat-findings/issues/64
- Payout line: https://github.com/code-423n4/2024-08-wildcat/blob/main/src/market/WildcatMarketWithdrawals.sol
