# SofamonExchange — `fillAskOrder` lets the filler take more than the order

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/fee-calculation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5 NFTs taken from an order of 2, paid with 1 ETH instead of 5 ETH |
| **Vulnerable contract** | `Exchange.fillAskOrder` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with value 1 ETH |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Fill size is not capped at the listed amount, and the payment is not `price * amount` |

## TL;DR

The maker's ask lists `orderAmount = 2` at 1 ETH each. `fillAskOrder` copies the calldata `order.amount` straight into the Sudoswap-style swap and sends `value: order.price`, not `order.price * order.amount`. A filler sets `amount` to 5, pays 1 ETH, and receives 5 NFTs. The fixed router caps the fill at `orderAmount` and requires `msg.value == price * fill`, so the same request of 5 pays 2 ETH and receives 2 NFTs.

## Background

Pashov Audit Group reviewed Sofamon v2 in August 2024 (`Sofamon/sofamon-v2-contracts` at `44f64fb0a0920cd11387d18e19e83fe6303dd89d`). `SofamonExchange` wraps Sudoswap pair swaps. `fulfillMultipleOrders` multiplies `order.price * order.amount`. `fillAskOrder` and `fillBidOrder` do not. The report notes that with the unscaled call, `order.amount` would have to stay 1. This reduction keeps the quoted call and shows the numeric consequence: the swap input is the calldata amount, the ETH attached is a single price, and the maker's listed size is never applied as a cap.

## The vulnerable code

```solidity
function fillAskOrder(FulfillOrder calldata order) public payable {
    uint256[] memory amounts = new uint256[](1);
    amounts[0] = order.amount;

    // @> VULN: pays order.price once and forwards order.amount with no cap at the listed size
    order.orderPool.swapTokenForSpecificNFTs{ value: order.price }(
        amounts, order.price, payable(msg.sender), false, address(0)
    );

    emit AskFilled(address(order.orderPool), msg.sender, order.nftId, order.amount, order.price);
}
```

`fulfillMultipleOrders` in the same review does scale the payment:

```solidity
order.orderPool.swapTokenForSpecificNFTs{ value: order.price * order.amount }(
    amounts, order.price * order.amount, payable(msg.sender), false, address(0)
);
```

The fix used by the control reads the listed size and charges for it:

```diff
-    amounts[0] = order.amount;
-    order.orderPool.swapTokenForSpecificNFTs{ value: order.price }(
-        amounts, order.price, payable(msg.sender), false, address(0)
-    );
+    uint256 cap = order.orderPool.orderAmount();
+    uint256 fill = order.amount > cap ? cap : order.amount;
+    require(msg.value == order.price * fill, "payment");
+    amounts[0] = fill;
+    order.orderPool.swapTokenForSpecificNFTs{ value: msg.value }(
+        amounts, msg.value, payable(msg.sender), false, address(0)
+    );
```

## Root cause

`amounts[0]` is taken from the filler's calldata, and the ETH value is `order.price` alone. The pool then transfers `amounts[0]` NFTs as long as `msg.value` equals the `maxExpected` argument, which the router also sets to `order.price`. The maker's stored `orderAmount` is not an input to this function, so a calldata amount above that listing is filled in full and underpaid.

## Preconditions

- The pool holds 10 NFTs and publishes `orderAmount = 2` at a unit price of 1 ETH.
- The filler can call `fillAskOrder` and attach 1 ETH.
- The pool trusts the amount array from the router. That is the wrapper's job to get right, which `fulfillMultipleOrders` does and `fillAskOrder` does not.

## Attack walkthrough

1. The exploit reads `orderAmount` and gets 2.
2. It builds a `FulfillOrder` with `amount = 5` and `price = 1 ETH`, and calls `fillAskOrder` with value 1 ETH.
3. The router sets `amounts[0] = 5` and calls `swapTokenForSpecificNFTs` with value 1 ETH.
4. The pool sets `take = 5`, transfers 5 NFTs to the filler, and stores `filled = 5`.
5. The filler's NFT balance is 5. The pool's ETH balance is 1 ETH. 5 is greater than the listed 2.

## Diagrams

```mermaid
flowchart TD
    A["Maker lists orderAmount of 2 at 1 ETH each"] --> B["Filler calls fillAskOrder with amount 5 and value 1 ETH"]
    B --> C["Router sets amounts 0 to 5"]
    C --> D["Swap is funded with order.price only"]
    D --> E["Pool transfers 5 NFTs and keeps 1 ETH"]
    E --> F["Filler holds 5, which is more than the order of 2"]
```

## Impact

The filler receives 5 NFTs and pays 1 ETH. The order offered 2 NFTs, which at the quoted unit price would have cost 2 ETH for a capped fill, or 5 ETH for an honest fill of 5. The pool is short 3 NFTs versus the listing and short 4 ETH versus a full payment for 5. The control path, given the same request of 5, caps the fill at 2, requires 2 ETH, and leaves the other 8 NFTs in the pool.

## PoC

```bash
cd 41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro_exp
forge test -vv
```

`test_exploit_fill_exceeds_order_amount` logs `order_amount: 2`, `taken: 5`, `paid_wei: 1000000000000000000`. `test_control_caps_fill_at_order_amount` asserts the filler receives 2, the pool records 2, 8 NFTs remain, and the pool holds 2 ETH.

## Fix

**Cap the fill at the listed amount and charge price times the fill.** `fillAskOrder` reads the pool's `orderAmount`, sets `fill` to `min(order.amount, orderAmount)`, and requires `msg.value == order.price * fill` before the swap. The swap is then funded with that `msg.value`, and the event reports `fill`. Nothing else changes: the storage layout and the `fillAskOrder` signature stay as they are, and `ExchangeFixed` is left unchanged.

```diff
     function fillAskOrder(FulfillOrder calldata order) public payable {
-        uint256[] memory amounts = new uint256[](1);
-        amounts[0] = order.amount;
-
-        // @> VULN: pays order.price once and forwards order.amount with no cap at the listed size
-        order.orderPool.swapTokenForSpecificNFTs{ value: order.price }(
-            amounts, order.price, payable(msg.sender), false, address(0)
-        );
-
-        emit AskFilled(address(order.orderPool), msg.sender, order.nftId, order.amount, order.price);
+        uint256 cap = order.orderPool.orderAmount();
+        uint256 fill = order.amount > cap ? cap : order.amount;
+        require(msg.value == order.price * fill, "payment");
+
+        uint256[] memory amounts = new uint256[](1);
+        amounts[0] = fill;
+
+        order.orderPool.swapTokenForSpecificNFTs{ value: msg.value }(
+            amounts, msg.value, payable(msg.sender), false, address(0)
+        );
+
+        emit AskFilled(address(order.orderPool), msg.sender, order.nftId, fill, order.price);
     }
```

**Why it stops the exploit.** `run()` still calls `fillAskOrder` with `amount` 5, `price` 1 ETH, and value 1 ETH. The listed `orderAmount` is 2, so `fill` is 2 and the required payment is 2 ETH. The `require` reverts with `payment` before `swapTokenForSpecificNFTs`. After the revert the filler holds 0 NFTs, the pool still holds 10 NFTs and 0 ETH, and `filled` is 0. The same request of 5 paid with 2 ETH transfers 2 NFTs and leaves 8 in the pool.

**Provenance.** Pashov H-03 recommends accounting for `order.amount`, and points at `fulfillMultipleOrders`, which sends `order.price * order.amount` ([Sofamon security review, August 2024](https://github.com/pashov/audits/blob/master/team/md/Sofamon-security-review-August.md)). The report names fixes-review commit `355d37a537290225d81f6c11ff28a77e685f19a5` on `Sofamon/sofamon-v2-contracts`; that repository is not public, so the shipped diff was not copied. This reduction also stores a listed `orderAmount` the calldata can exceed, and the pool transfers whatever `amounts[0]` the router passes. Scaling only by the calldata amount would still let a filler take 5 NFTs from a listing of 2 by paying 5 ETH. The patch uses the accounting already in this file's `ExchangeFixed`: cap the fill at `orderAmount` and require `msg.value == price * fill`.

**Verified with Foundry.** The patched copy is [patch/src/test/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro.sol](patch/src/test/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro.sol). [test/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro_patch.sol](test/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro_patch.sol) runs the same `Exploit` against it. The original test is the control.

```bash
cd 41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fill_exceeds_order_amount` (control, original code) | PASS: `order_amount` 2, `taken` 5, `paid_wei` 1000000000000000000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `payment`; filler balance 0; pool keeps 10 NFTs and 0 ETH; `filled` is 0 |
| `test_patched_capsFillAndChargesUnitPrice` (functionality) | PASS: amount 2 paid with 2 ETH transfers 2 and leaves 8; amount 5 paid with 2 ETH transfers another 2, and the pool holds 4 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `require` that rejects 1 ETH for a capped fill of 2.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Sofamon-security-review-August.md
- Reviewed source: https://github.com/Sofamon/sofamon-v2-contracts/tree/44f64fb0a0920cd11387d18e19e83fe6303dd89d
