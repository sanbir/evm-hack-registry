# IOTA Heroes — cancelTradeOer pays the same order until the post is empty

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Protocol** | IOTA Heroes TradingPost |
| **Finding** | AuditOne, AuditVault 21014 |
| **Vulnerable code** | `TradingPost.cancelTradeOer` |
| **Harm** | A 1 ETH order is refunded six times. The seller receives 6 ETH. The post, which also held 5 ETH for other sellers, ends at 0. Closing first refunds 1 ETH and leaves 5 ETH. |
| **Chain** | local synthetic |

## TL;DR

`cancelTradeOer` sends `o.price` to the seller and only afterwards sets `orders[id].open = false`. There is no reentrancy guard. The seller re-enters on the refund, the order is still open, and the same price is paid again until the contract's ETH is gone.

The cited `TradingPost.sol` lines at commit `3e345747` are unpublished. The reduction keeps the function name and the order the report states: the external call, then the state update.

## The vulnerable code

```solidity
function cancelTradeOer(uint256 id) external {
    Order memory o = orders[id];
    require(o.open && o.seller == msg.sender, "order");
    // @> VULN: refund call happens before orders[id] is closed
    (bool ok,) = msg.sender.call{value: o.price}("");
    require(ok, "refund");
    orders[id].open = false;
}
```

The control clears `open` before the call.

## Root cause

`o` is a memory copy. Storage still says the order is open while the ETH is in flight. The recipient is `msg.sender`, who is allowed to cancel, so the re-entered call passes the same checks and pays `o.price` from whatever ETH the post holds.

## Preconditions

The caller is the seller of an open order. The post's ETH balance is greater than that one order. Here the price is 1 ETH and the post holds 6 ETH.

## Attack walkthrough

1. Seed order 7 for the seller at 1 ETH. Fund the post with 6 ETH.
2. The seller calls `cancelTradeOer(7)`.
3. The refund of 1 ETH hits the seller. The order is still open, so `receive` calls `cancelTradeOer` again.
4. That repeats while the post holds at least 1 ETH. Six payments of 1 ETH land on the seller.
5. The post balance is 0.

The control marks the order closed before the call. The re-entered cancel reverts and is caught. The seller receives 1 ETH. 5 ETH stays in the post.

## Diagrams

```mermaid
flowchart TD
    A["Post holds 6 ETH and one open 1 ETH order"] --> B["Seller calls cancelTradeOer"]
    B --> C["VULN: 1 ETH is sent before open is cleared"]
    C --> D["Seller re-enters cancel on the same order"]
    D --> E["Price is paid once per entry"]
    E --> F["Seller holds 6 ETH and the post is empty"]
    F --> G["Close-first control pays 1 ETH and leaves 5 ETH"]
```

## Impact

Every other seller's ETH in the post can be pulled by cancelling one order. Here 6 ETH leaves and 5 ETH of it was not this order. The fix pays exactly the 1 ETH price.

## Remediation

Set `orders[id].open = false` before the refund, and add `nonReentrant` on `cancelTradeOer`.

## Fix

**Close the order before the refund and reject a re-entered cancel.** `cancelTradeOer` sets `orders[id].open = false` before it pays `o.price`, and a `nonReentrant` lock rejects a second entry. Storage gains one `uint256` after `orders`. The function selector is unchanged.

```diff
     mapping(uint256 => Order) public orders;
+    uint256 private locked;
+
+    modifier nonReentrant() {
+        require(locked == 0, "reentrant");
+        locked = 1;
+        _;
+        locked = 0;
+    }
 
     function seed(uint256 id, address seller, uint256 price) external {
         orders[id] = Order(seller, price, true);
     }
 
     function fund() external payable {}
 
-    function cancelTradeOer(uint256 id) external virtual {
+    function cancelTradeOer(uint256 id) external virtual nonReentrant {
         Order memory o = orders[id];
         require(o.open && o.seller == msg.sender, "order");
-        // @> VULN: refund call happens before orders[id] is closed
+        orders[id].open = false;
         (bool ok,) = msg.sender.call{value: o.price}("");
         require(ok, "refund");
-        orders[id].open = false;
     }
```

**Why it stops the exploit.** The seller's `receive` calls `cancelTradeOer` again while the 1 ETH refund is in flight. That second entry reverts with `reentrant` and is caught. The order is already closed, so the price is paid once. `Exploit.run` then hits `require(address(attacker).balance == 6 ether)` and reverts with `drained`. The recorded run rolls back: the seller holds 0 and the post holds 0, instead of 6 ETH and an empty post.

**Provenance.** This is the mitigation in AuditOne's "Contract funds can be drained out" ([report](https://github.com/solodit/solodit_content/blob/main/reports/AuditOne/2023-04-13-Lotaheros.md)): a non-reentrancy guard, and the state change before the external call. `TradingPost.sol` at commit `3e345747` is unpublished, and commit `9ef930a` (AuditOne marks the high findings resolved) is not public, so the patch applies that recommendation to this reduction. The report says the real file already imports OpenZeppelin's `ReentrancyGuard`; this file has no OpenZeppelin dependency, so the lock is local and checks the same thing. No unpublished bytecode was reconstructed.

**Verified with Foundry.** The patched copy is [patch/src/test/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma.sol](patch/src/test/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma.sol). [test/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma_patch.sol](test/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma_patch.sol) runs the same `Exploit` against it.

```bash
cd 21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cancel_reenters_until_the_post_is_empty` (control, original code) | PASS: seller receives 6 ETH, post ends at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `drained`; seller and post stay at 0. A later cancel on the same post pays 1 ETH and leaves 5 ETH |
| `test_patched_cancelRefundsTheOrderOnce` (honest cancel, lock released) | PASS: seller receives 1 ETH then 1 ETH for a second order, post left at 4 ETH; a repeat cancel reverts with `order`. A re-entering seller is paid 1 ETH, the post keeps 5 ETH, and the caught revert is `reentrant` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed post. "Go to the fix" stops on `orders[id].open = false`, the write that now happens before the refund.

## How to reproduce

```bash
cd 21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma.md
- AuditOne report: https://github.com/solodit/solodit_content/blob/main/reports/AuditOne/2023-04-13-Lotaheros.md
- Cited source, now unpublished: https://github.com/Crelde/IOTA-Heroes-Contracts/blob/3e345747f723637c0a1ce884d1ae0e1584015e98/contracts/TradingPost.sol#L154
