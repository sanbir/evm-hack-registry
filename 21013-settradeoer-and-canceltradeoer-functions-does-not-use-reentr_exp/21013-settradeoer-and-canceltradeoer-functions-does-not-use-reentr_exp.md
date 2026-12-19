# IOTA Heroes — setTradeOer refunds before the order is closed

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/access-control/missing-modifier

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Protocol** | IOTA Heroes TradingPost |
| **Finding** | AuditOne, AuditVault 21013 |
| **Vulnerable code** | `TradingPost.setTradeOer` |
| **Harm** | A seller whose order price is 1 ETH re-enters and is paid 5 ETH, plus 500 gold. The post ends empty. Closing the order first pays 1 ETH and 100 gold and leaves 4 ETH. |
| **Chain** | local synthetic |

## TL;DR

`setTradeOer` and `cancelTradeOer` are the two TradingPost functions the review says transfer tokens and ETH without `ReentrancyGuard`. On `setTradeOer` the bonus token and the ETH refund both go out before the order is closed. The seller's contract re-enters and the same 1 ETH price is paid again out of other sellers' escrow.

The Crelde repo at `3e345747` is no longer published. This reduction keeps the function name and that order: external transfer, then the state write.

## The vulnerable code

```solidity
function setTradeOer(uint256 id) external payable {
    Order memory prev = orders[id];
    require(prev.seller == msg.sender && prev.open, "order");
    gold.transfer(msg.sender, BONUS);
    // @> VULN: ETH refund is sent before the order is closed, with no reentrancy guard
    (bool ok,) = msg.sender.call{value: prev.price}("");
    require(ok, "refund");
    if (msg.value > 0) orders[id].price = msg.value;
}
```

The control sets `orders[id].open = false` before either transfer.

## Root cause

The refund uses a memory copy of an order that storage still marks open. Nothing blocks the seller from entering `setTradeOer` again on that call. Each entry pays `prev.price` and `BONUS` from the contract's shared balances.

## Preconditions

The caller is the seller of an open order priced at 1 ETH. The post holds 5 ETH of other escrow and 500 gold. The seller is a contract.

## Attack walkthrough

1. Seed the seller's order at 1 ETH. Fund the post with 5 ETH and 500 gold.
2. The seller calls `setTradeOer` with no new value, so the price is not replaced.
3. Each entry transfers 100 gold, then sends 1 ETH, then re-enters while the order is open.
4. Five entries later the seller holds 5 ETH and 500 gold. The post's ETH balance is 0.

The control closes the order first. The re-entered call reverts and is caught. The seller receives 1 ETH and 100 gold. 4 ETH stays in the post.

## Diagrams

```mermaid
flowchart TD
    A["Post holds 5 ETH and an open 1 ETH order"] --> B["Seller calls setTradeOer"]
    B --> C["Bonus gold is transferred"]
    C --> D["VULN: 1 ETH refund while the order is still open"]
    D --> E["Seller re-enters setTradeOer"]
    E --> F["Same price is paid until the post is empty"]
    F --> G["Seller holds 5 ETH and 500 gold"]
    G --> H["Close-first control pays 1 ETH and leaves 4 ETH"]
```

## Impact

Other sellers' ETH in the post is paid to the caller, and the gold bonus is paid once per re-entry. Here that is 5 ETH and 500 gold against a single 1 ETH order. A guard, or closing the order before the calls, pays 1 ETH and 100 gold.

## Remediation

Write `open = false` before the token transfer and the ETH call, and put `nonReentrant` on `setTradeOer` and `cancelTradeOer`.

## Fix

**Close the order and guard setTradeOer before the refund.** `setTradeOer` takes a `nonReentrant` lock, stored in `_locked` after the last state variable, and writes `orders[id].open = false` before the gold transfer and the ETH refund. The price update is unchanged. No other function, the storage layout of the existing variables, or the external interface changes. `cancelTradeOer` is not in this reduction.

```diff
     uint256 public constant BONUS = 100;
     Gold public gold;
     mapping(uint256 => Order) public orders;
+    bool private _locked;

+    modifier nonReentrant() {
+        require(!_locked, "ReentrancyGuard: reentrant call");
+        _locked = true;
+        _;
+        _locked = false;
+    }
+
     constructor(Gold gold_) {
         gold = gold_;
     }
...
-    function setTradeOer(uint256 id) external payable virtual {
+    function setTradeOer(uint256 id) external payable virtual nonReentrant {
         Order memory prev = orders[id];
         require(prev.seller == msg.sender && prev.open, "order");
+        orders[id].open = false;
         gold.transfer(msg.sender, BONUS);
-        // @> VULN: ETH refund is sent before the order is closed, with no reentrancy guard
         (bool ok,) = msg.sender.call{value: prev.price}("");
         require(ok, "refund");
         if (msg.value > 0) orders[id].price = msg.value;
```

**Why it stops the exploit.** The seller's `receive` calls `setTradeOer` again during the 1 ETH refund. On the patched code that order is already closed and the `nonReentrant` lock is held, so the re-entered call reverts with `ReentrancyGuard: reentrant call` and the exploit's `try/catch` swallows it. The outer call pays 1 ETH and 100 gold and leaves 4 ETH in the post. `run()` then hits `require(balance == 5 ether)` and reverts with `eth drained`, so the recorded profit is 0.

**Provenance.** AuditOne's recommendation is to use OpenZeppelin `ReentrancyGuard`, or another method that makes `setTradeOer` and `cancelTradeOer` atomic ([Lotaheros report](https://github.com/solodit/solodit_content/blob/main/reports/AuditOne/2023-04-13-Lotaheros.md)). The cited Crelde commit `3e345747` is unpublished, and the AuditOne project page marks the high findings resolved without a public diff, so this is the recommendation applied to the reduction rather than a copied fix commit. The reduction has no OpenZeppelin import and no `cancelTradeOer`. The guard is inlined with the v4 revert string `ReentrancyGuard: reentrant call`. The reduction also never writes `open = false`, so a later call would pay `prev.price` again even with the guard; the patch closes the order before either transfer, which is the control already in this folder and the remediation above. Finding 21014 states that same checks-effects-interactions step for `cancelTradeOer`.

**Verified with Foundry.** The patched copy is [patch/src/test/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr.sol](patch/src/test/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr.sol). [test/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr_patch.sol](test/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr_patch.sol) runs the same `Exploit` against it.

```bash
cd 21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_setTradeOer_reenters_and_drains_escrow` (control, original code) | PASS: seller takes 5 ETH and 500 gold, post balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `eth drained`; replayed steps pay 1 ETH and 100 gold, leave 4 ETH, and the re-entered call reverts with `ReentrancyGuard: reentrant call` |
| `test_patched_refundPaysOnceAndPriceUpdateStillWorks` (functionality) | PASS: a seller is refunded 1 ETH and 100 gold, a second call reverts with `order`, and a 2 ETH update records price 2, closes that order, and leaves the new deposit in the post |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `TradingPost`. "Go to the fix" stops on the guard that refuses the re-entered `setTradeOer`.

## How to reproduce

```bash
cd 21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr.md
- AuditOne report: https://github.com/solodit/solodit_content/blob/main/reports/AuditOne/2023-04-13-Lotaheros.md
- Cited source, now unpublished: https://github.com/Crelde/IOTA-Heroes-Contracts/blob/3e345747f723637c0a1ce884d1ae0e1584015e98/contracts/TradingPost.sol
