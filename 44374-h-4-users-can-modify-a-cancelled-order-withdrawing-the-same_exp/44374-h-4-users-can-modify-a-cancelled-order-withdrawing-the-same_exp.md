# Oku OracleLess: a cancelled order can be modified to withdraw its escrow twice

> **Vulnerability classes:** vuln/logic/missing-check · vuln/defi/direct-drain · vuln/accounting/double-spend
>
> **Reproduction:** the test deploys the real, unmodified `OracleLess` and `AutomationMaster` from the audited Oku repo (only the opaque order tokens are minimal real ERC20s) and runs the real cancel → modify path to withdraw the same escrow twice, draining a second depositor's funds.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same.md -->
<!-- date: 2024-11 -->

## Root cause

`OracleLess.cancelOrder` → `_cancelOrder` removes an order's id from `pendingOrderIds` and refunds `order.amountIn` to the recipient, but it **never deletes `orders[orderId]`**. The order struct is left fully populated:

```solidity
function _cancelOrder(Order memory order) internal returns (bool) {
    for (uint96 i = 0; i < pendingOrderIds.length; i++) {
        if (pendingOrderIds[i] == order.orderId) {
            pendingOrderIds = ArrayMutation.removeFromArray(i, pendingOrderIds);
            order.tokenIn.safeTransfer(order.recipient, order.amountIn); // refund #1
            emit OrderCancelled(order.orderId);
            return true;
        }
    }
    return false;
}
```

`modifyOrder` → `_modifyOrder` then re-reads `orders[orderId]` and only checks `msg.sender == order.recipient`. It never checks that the order is still pending/active, so the owner of an already-cancelled order can reduce it and be refunded **again**:

```solidity
uint256 newAmountIn = order.amountIn;          // still 1e18 for a cancelled order
...
} else {
    require(amountInDelta < order.amountIn, "invalid delta");
    newAmountIn -= amountInDelta;
    order.tokenIn.safeTransfer(order.recipient, amountInDelta); // refund #2
}
```

The second refund is paid from the contract's remaining balance, i.e. **other depositors' escrows**. Repeating cancel-then-modify drains the whole contract. The same flaw exists in `Bracket` and `StopLimit`; `OracleLess` is the minimal representative cited by the finding.

The real contract is vendored at [`src/oku/contracts/automatedTrigger/OracleLess.sol`](src/oku/contracts/automatedTrigger/OracleLess.sol).

## Exploit walkthrough (numbers from the test)

1. An honest depositor escrows a real `1e18` order → `OracleLess` holds `1e18`.
2. The attacker escrows their own `1e18` order → `OracleLess` holds `2e18`, attacker holds `0`.
3. `cancelOrder(id)` refunds the attacker `1e18` (withdrawal #1). `orders[id]` still has `amountIn = 1e18`.
4. `modifyOrder(id, …, amountInDelta = 1e18 - 1, increasePosition = false)` refunds the attacker `1e18 - 1` (withdrawal #2) — paid out of the honest depositor's escrow.
5. The attacker deposited `1e18` and walks away with `2e18 - 1`; the pool is left with `1` wei. **Net theft ≈ 1e18 (999999999999999999 wei)**, exactly the honest depositor's escrow.

```mermaid
sequenceDiagram
    actor Honest as Honest depositor
    actor Att as Attacker
    participant OL as OracleLess (real)
    Honest->>OL: createOrder(amountIn=1e18)
    Note over OL: holds 1e18 (honest)
    Att->>OL: createOrder(amountIn=1e18)
    Note over OL: holds 2e18
    Att->>OL: cancelOrder(id)
    OL-->>Att: refund #1 = 1e18
    Note over OL: orders[id] NOT cleared<br/>amountIn still 1e18
    Att->>OL: modifyOrder(id, delta=1e18-1, decrease)
    OL-->>Att: refund #2 = 1e18-1
    Note over OL: honest escrow drained to 1 wei
```

## Fix

**Refuse to modify an order that is no longer pending.** `_modifyOrder()` now requires the order id
to still be in `pendingOrderIds` before it pays anything out or stores the new order; a new internal
helper `_isPending()` does the lookup with the same loop `_cancelOrder` already uses. Storage layout
and the external interface (including `modifyOrder`'s signature) are unchanged.

```diff
         //fetch order
         Order memory order = orders[orderId];
-
+        require(_isPending(orderId), "order doesn't exist"); // FIX: a cancelled (or filled) order can no longer be modified
         require(msg.sender == order.recipient, "only order owner");
@@
+
+    ///@notice FIX: true only while @param orderId is still in pendingOrderIds
+    ///@notice cancelled and filled orders are removed from it but stay in `orders`
+    function _isPending(uint96 orderId) internal view returns (bool) {
+        for (uint96 i = 0; i < pendingOrderIds.length; i++) {
+            if (pendingOrderIds[i] == orderId) {
+                return true;
+            }
+        }
+        return false;
+    }
 }
```

**Why it stops the exploit.** The attack's second withdrawal is `modifyOrder` shrinking an order that
`cancelOrder` has already refunded. `cancelOrder` removes the id from `pendingOrderIds`, so the new
check fails with `order doesn't exist` before the refund line runs. The revert unwinds the whole
`run()`, cancel included: the attacker keeps exactly the `1e18` ORD it started with and `OracleLess`
still holds the honest depositor's `1e18` ORD (vulnerable run: attacker `2e18 - 1`, pool `1` wei).
Live orders can still be increased, decreased and cancelled.

**Provenance.** Oku fixed Sherlock issue #542 in
[gfx-labs/oku-custom-order-types PR #1](https://github.com/gfx-labs/oku-custom-order-types/pull/1),
commit [`99cc68e`](https://github.com/gfx-labs/oku-custom-order-types/commit/99cc68e2d2597e10df3ff249514e5c7baff4fcc6)
("pending order idx check for order modification"): `modifyOrder` takes a new `pendingOrderIdx`
argument and requires `order.orderId == pendingOrderIds[pendingOrderIdx]` with the same
`order doesn't exist` message. The patch keeps that check and message but finds the id by scanning
`pendingOrderIds` instead of trusting a caller-supplied index, so `modifyOrder`'s signature and the
PoC's call stay unchanged. Oku applied the same check to `Bracket` and `StopLimit`, which are not part
of this PoC. The patch is applied to the flattened copy of the contracts that the Playground runs.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same.sol](patch/src/test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same.sol);
[test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same_patch.sol](test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same_patch.sol)
runs the same `Exploit` against it.

```bash
# from this folder
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_cancelled_order_modified_to_double_withdraw_drains_other_depositor` (control, original code) | PASS: attacker deposits `1e18`, withdraws `2e18 - 1`; pool drained to `1` wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `order doesn't exist`; attacker still `1e18`, pool keeps the honest `1e18` |
| `test_patched_cancelThenModifyReverts` (attack step by step) | PASS: cancel refunds `1e18` once; the follow-up `modifyOrder` reverts, no second refund |
| `test_patched_modifyPendingOrderStillWorks` (functionality) | PASS: a live order is decreased (`0.5e18` refunded), increased (`1e18` pulled), then cancelled for the remaining `2.5e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `OracleLess`. "Go to the fix" stops on the new `require(_isPending(orderId), ...)`
line in `_modifyOrder`, where the cancelled order is rejected.

## Reproduce

```bash
# from the evm-hack-registry root
_shared/run-poc/run_poc.sh 44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same_exp -vvvvv
```

Expected: `1 passed`. The test in [`test/44374-…_exp.sol`](test/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same_exp.sol) asserts the attacker's balance rises from `1e18` to `2e18 - 1` while the contract is drained to `1` wei.

## Sources

- [AuditVault finding #44374](https://github.com/Auditware/AuditVault/blob/main/findings/44374-h-4-users-can-modify-a-cancelled-order-withdrawing-the-same.md)
- [Sherlock Oku contest (issue #542)](https://github.com/sherlock-audit/2024-11-oku-judging/issues/542)
- Audited source: [`sherlock-audit/2024-11-oku` @ `ee3f781`](https://github.com/sherlock-audit/2024-11-oku/blob/ee3f781a73d65e33fb452c9a44eb1337c5cfdbd6/oku-custom-order-types/contracts/automatedTrigger/OracleLess.sol#L171-L225)
- Fix: [gfx-labs/oku-custom-order-types PR #1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)
