# Notional Exponent H-3: Dinero withdraw manager over-withdraws via batch-ID overlap

> **Vulnerability classes:** aggregate-vs-per-request accounting · shared-batch overlap · token overwithdrawal
>
> **Reproduction:** a faithful minimal reproduction of `DineroWithdrawRequestManager`
> `_initiateWithdrawImpl` / `_finalizeWithdrawImpl` (Sherlock `2025-06-notional-exponent`,
> `withdraws/Dinero.sol` @ main). The vulnerable finalize loop is reproduced **verbatim**
> (marked `@>`); PirexETH, the upxETH ERC-1155 receipt, WETH, and a second depositor are
> faithful minimal doubles. Local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit.md -->
<!-- date: 2025-06 -->

## Root cause

A withdrawal request encodes a **batch range** `[initialBatchId, finalBatchId]` captured
around `PirexETH.initiateRedemption`. The request id is made unique with a nonce — but the
comment itself flags the real hazard: *"Initial and final batch ids may overlap between
requests."*

`_finalizeWithdrawImpl` then claims per batch, aggregate-style:

```solidity
for (uint256 i = initialBatchId; i <= finalBatchId; i++) {
    uint256 assets = upxETH.balanceOf(address(this), i);   // @> whole batch, not this request's share
    if (assets == 0) continue;
    PirexETH.redeemWithUpxEth(i, assets, address(this));
    tokensClaimed += assets;
}
```

`upxETH` is an ERC-1155 keyed by `batchId`, and the manager holds the **sum** of every
request that landed in batch `i`. The finalize loop redeems that entire aggregate balance
for whoever finalizes first — it never tracks the per-request contribution. So when two
requests overlap on a batch, the **first finalizer drains the whole batch**, taking the
other request's tokens; the second finalizer finds the batch empty and gets nothing.

## Impact

- **Direct token overwithdrawal / theft of another user's withdrawal.** Any user whose
  request shares a batch with the attacker's request loses their redeemable amount to the
  attacker, who over-withdraws by exactly the victim's share.
- In the PoC, attacker and victim each queue 50; both land in batch 5. The attacker
  finalizes first and receives **100** (own 50 + victim's 50); the victim receives **0**.

## Attack walkthrough

```mermaid
flowchart TD
  A["Victim queues 50 → batch 5"] --> C["Manager holds 100 upxETH of batch 5 (50 + 50)"]
  B["Attacker queues 50 → batch 5"] --> C
  C --> D["Attacker finalizes first"]
  D --> E["assets = upxETH.balanceOf(this, 5) = 100 (aggregate)"]
  E --> F["redeem 100 → attacker receives 100"]
  F --> G["Victim finalizes → batch empty → receives 0"]
```

## PoC

Registry (Foundry, local deploy — exploit path + a per-request-tracking control):

```bash
cd 62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw_exp
forge test -vv
```

Expected: `test_attacker_overwithdrawsSharedBatch` PASS (attacker drains the full 100; 50
routed to the sink as the stolen share; victim gets 0) and `test_control_fixedClaimsPerRequestShare`
PASS (the fixed manager tracks each request's amount and claims exactly 50, leaving the
other 50 intact). The browser EVM Playground is served at
`/hacks/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw/`.

## Remediation

Track the per-request upxETH contribution at initiation and, on finalize, redeem only that
request's share (capped by the batch balance) — never the aggregate `balanceOf(this, i)`:

```solidity
// record amount per request on initiate; on finalize:
uint256 assets = requestAmount[requestId];
requestAmount[requestId] = 0;
PirexETH.redeemWithUpxEth(i, assets, address(this));
```

## Fix

**Give each withdrawal request its own upxETH holder and redeem only that holder's balance.**
`_initiateWithdrawImpl` deploys a `DineroCooldownHolder` for every request; the holder runs the
PirexETH redemption, so the upxETH minted for that request lands in the holder, and the request id
is the holder's address. `_finalizeWithdrawImpl` and `canFinalizeWithdrawRequest` read only that
holder. The manager's external interface (`initiateWithdraw`, `finalizeWithdraw`,
`canFinalizeWithdrawRequest`) and its storage layout are unchanged. This is the design Notional
shipped for this finding ([notional-v4 PR #20](https://github.com/notional-finance/notional-v4/pull/20)).

```diff
     {
-        uint256 initialBatchId = PirexETH.batchId();
-        pxETH.approve(address(PirexETH), amountToWithdraw);
-        PirexETH.initiateRedemption(amountToWithdraw, address(this), false);
-        uint256 finalBatchId = PirexETH.batchId();
-        uint256 nonce = ++s_batchNonce;
+        // FIX: each request gets its own holder, which receives this request's upxETH and nothing else
+        DineroCooldownHolder holder = new DineroCooldownHolder(PirexETH, upxETH, pxETH);
+        pxETH.approve(address(holder), amountToWithdraw);
+        holder.startCooldown(amountToWithdraw);
 
-        // Initial and final batch ids may overlap between requests so the nonce is used to ensure uniqueness
-        require(initialBatchId < MAX_BATCH_ID);
-        require(finalBatchId < MAX_BATCH_ID);
-        // @> the requestId is unique (nonce), but the CLAIMING below is per-batch aggregate
-        return nonce << 240 | initialBatchId << 120 | finalBatchId;
+        return uint256(uint160(address(holder)));
     }
 
         if (finalized) {
-            (uint256 initialBatchId, uint256 finalBatchId) = _decodeBatchIds(requestId);
-
-            for (uint256 i = initialBatchId; i <= finalBatchId; i++) {
-                // @> BUG: claims the manager's ENTIRE balance of batch i (summed across
-                // @> ALL requests in that batch), not this request's share. The first
-                // @> finalizer of an overlapping batch drains the others' tokens.
-                uint256 assets = upxETH.balanceOf(address(this), i);
-                if (assets == 0) continue;
-                PirexETH.redeemWithUpxEth(i, assets, address(this));
-                tokensClaimed += assets;
-            }
+            DineroCooldownHolder holder = DineroCooldownHolder(payable(address(uint160(requestId))));
+            // FIX: redeem only the upxETH held by this request's own holder; another request's
+            // share in the same batch sits in its own holder and cannot be claimed here
+            tokensClaimed = holder.finalizeCooldown();
         }
 
+contract DineroCooldownHolder {
+    function startCooldown(uint256 amountToWithdraw) external onlyManager {
+        require(initialBatchId == 0 && finalBatchId == 0);
+
+        pxETH.transferFrom(manager, address(this), amountToWithdraw);
+        initialBatchId = PirexETH.batchId();
+        pxETH.approve(address(PirexETH), amountToWithdraw);
+        PirexETH.initiateRedemption(amountToWithdraw, address(this), false);
+        finalBatchId = PirexETH.batchId();
+    }
+
+    function finalizeCooldown() external onlyManager returns (uint256 tokensClaimed) {
+        uint256 i = initialBatchId;
+        uint256 end = finalBatchId;
+
+        for (; i <= end; i++) {
+            uint256 assets = upxETH.balanceOf(address(this), i); // this holder's balance = this request's share
+            if (assets == 0) continue;
+            PirexETH.redeemWithUpxEth(i, assets, address(this));
+            tokensClaimed += assets;
+        }
+        (bool ok,) = manager.call{value: tokensClaimed}("");
+        require(ok, "eth send failed");
+    }
+}
```

`canFinalizeWithdrawRequest` reads the batch range from the holder and sums
`upxETH.balanceOf(address(holder), i)` instead of the manager's balance, and `_decodeBatchIds` is
removed because the request id no longer encodes batch ids. The holder's state variables,
constructor and `onlyManager` modifier are left out above; the full diff is
[patch/fix.diff](patch/fix.diff).

**Why it stops the exploit.** The attack relies on both requests' upxETH of batch 5 sitting in one
account, so the first finalizer's `balanceOf(this, 5)` returns 100. With the fix the victim's 50
upxETH and the attacker's 50 are minted to two different holders. The attacker finalizes first and
its holder redeems 50; the victim's finalize then redeems the 50 in the victim's holder. In the
same `Exploit.run()` the attacker ends with 50 WETH (its own deposit), the victim with 50, and
`stolen = 50 - 50 = 0` WETH goes to the sink.

**Provenance.** Notional fixed this finding in notional-v4 PR #20 (merge commit `5e4786c`) by
moving each request's redemption into its own cloned `DineroCooldownHolder`. The finding's
recommendation (per-request balance mappings inside the manager, which the Remediation section
above follows) is not what shipped. The patch ports the shipped design to this PoC's model with
three adaptations: the holder is deployed with `new` instead of OpenZeppelin `Clones`, it pulls
the pxETH with `transferFrom` because the PoC's pxETH double has no `transfer`, and it sends the
redeemed ETH back to the manager, which wraps it as WETH as before. The PR's unrelated change of
`>` to `>=` in `canFinalizeWithdrawRequest` is not adopted, and `s_batchNonce` stays declared so
the storage layout does not change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw.sol](patch/src/test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw.sol);
[test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw_patch.sol](test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_overwithdrawsSharedBatch` (control, original code) | PASS: attacker receives 100 WETH, 50 of it stolen to the sink; victim receives 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: attacker receives 50 WETH, 0 to the sink, victim receives 50; the manager holds no upxETH of batch 5 |
| `test_patched_overlappingRequestsPaidSeparately` (functionality) | PASS: requests of 30 and 70 in the same batch, finalized in reverse order, pay exactly 30 and 70 WETH; a second finalize pays 0 |
| `test_patched_holderOnlyCallableByManager` (functionality) | PASS: calling a holder's `finalizeCooldown()` directly reverts with `only manager`; the holder keeps its 50 upxETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the attacker's finalize, which now
redeems only the 50 upxETH in its own holder.

## References

- Sherlock 2025-06-notional-exponent, issue #297: https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/297
- Vulnerable code: https://github.com/sherlock-audit/2025-06-notional-exponent/blob/82c87105f6b32bb362d7523356f235b5b07509f9/notional-v4/src/withdraws/Dinero.sol#L51
