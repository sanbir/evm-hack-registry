# Debita: TaxTokensReceipt cannot be sold into a buy order

> **Vulnerability classes:** `vuln/access-control/broken-logic` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice cannot sell receipt 1. Bob's 1000 USDC stays in the buy order |
| **Vulnerable contract** | `TaxTokensReceipt.transferFrom` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | allowlist omits buy orders |

## TL;DR

`sellNFT` transfers the wanted receipt into the buy order. `TaxTokensReceipt.transferFrom` reverts unless `from` or `to` is a borrow order, a lend order, or a loan. A buy order is none of those. Alice's sale reverts, she is paid 0, and the 1000 USDC Bob escrowed never moves.

## The vulnerable code

```solidity
bool isReceiverAddressDebita = registry.isBorrowOrderLegit(to)
    || registry.isLendOrderLegit(to)
    || registry.isSenderALoan(to);
bool isSenderAddressDebita = registry.isBorrowOrderLegit(from)
    || registry.isLendOrderLegit(from)
    || registry.isSenderALoan(from);
require(
    isReceiverAddressDebita || isSenderAddressDebita,
    "TaxTokensReceipts: Debita not involved"
); // @> VULN
```

The recommended fix also accepts `isBuyOrderLegit` on both sides.

## Root cause

The transfer override was written for the three contracts that already move receipts. Buy orders were added later and were not added to the same allowlist. `sellNFT` has no other way to take the NFT.

## Preconditions

- Alice owns a `TaxTokensReceipt`.
- A buy order for that receipt is active and holds 1000 USDC.
- Alice is not herself a loan, borrow order, or lend order.

## Attack walkthrough

1. Mint receipt 1 to Alice and fund the buy order with 1000 USDC.
2. Mark unrelated borrow, lend, and loan addresses so the allowlist is non-empty.
3. Alice calls `sellNFT(1)`.
4. `transferFrom` reverts with `TaxTokensReceipts: Debita not involved`.
5. The receipt owner is still Alice. Her USDC balance is 0. The order still holds 1000.

## Diagrams

```mermaid
flowchart TD
    A["Bob funds a buy order with 1000 USDC"] --> B["Alice calls sellNFT with her TaxTokensReceipt"]
    B --> C["transferFrom checks borrow, lend, and loan allowlists"]
    C --> D["VULN neither side is on those lists"]
    D --> E["Sale reverts"]
    E --> F["Receipt stays with Alice and 1000 USDC stays in the order"]
```

## Impact

The limit-order path for this receipt cannot be used. Buyers who escrowed USDC against a TaxTokensReceipt cannot be filled. A control that marks the seller as a loan pays Alice the 1000 and moves the receipt, which is the transfer the buy-order allowlist was supposed to permit.

## Remediation

Treat a legitimate buy order as a Debita counterparty in both the sender and receiver checks, matching the patch in the Sherlock issue.

## Fix

**Accept a legitimate buy order as a Debita transfer counterparty.** `TaxTokensReceipt.transferFrom` now also accepts `registry.isBuyOrderLegit` on `from` or `to`. The Registry gains a `buyOrder` mapping, and the buy order marks itself at construction the way `buyOrderFactory.createBuyOrder` sets `isBuyOrderLegit`. Storage of the original three allowlists is unchanged; the new mapping is appended.

```diff
     mapping(address => bool) public loan;
+    mapping(address => bool) public buyOrder;
 
     function markLoan(address a) external {
         loan[a] = true;
     }
 
+    function markBuy(address a) external {
+        buyOrder[a] = true;
+    }
+
     function isSenderALoan(address a) external view returns (bool) {
         return loan[a];
     }
+
+    function isBuyOrderLegit(address a) external view returns (bool) {
+        return buyOrder[a];
+    }
 }
```

```diff
         bool isReceiverAddressDebita = registry.isBorrowOrderLegit(to) || registry.isLendOrderLegit(to)
-            || registry.isSenderALoan(to);
+            || registry.isBuyOrderLegit(to) || registry.isSenderALoan(to);
         bool isSenderAddressDebita = registry.isBorrowOrderLegit(from) || registry.isLendOrderLegit(from)
-            || registry.isSenderALoan(from);
+            || registry.isBuyOrderLegit(from) || registry.isSenderALoan(from);
         require(
             isReceiverAddressDebita || isSenderAddressDebita,
             "TaxTokensReceipts: Debita not involved"
-        ); // @> VULN: a buy order is neither borrower, lender, nor loan, so every sellNFT transfer reverts
+        ); // FIX: a legitimate buy order is a Debita counterparty, so sellNFT can move the receipt
```

```diff
     constructor(Cash _cash, address receipt) {
         cash = _cash;
         buyInformation = BuyInformation({isActive: true, availableAmount: 1000 ether, wantedToken: receipt});
+        TaxTokensReceipt(receipt).registry().markBuy(address(this));
     }
```

**Why it stops the exploit.** `sellNFT` still calls `transferFrom(Alice, buyOrder, 1)`. The buy order is now a legitimate Debita receiver, so the require passes, the receipt moves, and Alice is paid 1000. The PoC's `run()` still requires `saleReverted`; that check reverts with `sale succeeded` and the run is rolled back. Replaying the same sale on those contracts pays Alice 1000, empties the order's escrow, and leaves the receipt with the buy order. A transfer with no Debita party on either side still reverts with `TaxTokensReceipts: Debita not involved`.

**Provenance.** This is the mitigation in [Sherlock issue 560](https://github.com/sherlock-audit/2024-10-debita-judging/issues/560): add `isBuyOrderLegit` on both sides of `transferFrom`. The issue is labeled Sponsor Confirmed and Won't Fix; no protocol fix commit was found. The PoC Registry stands in for the factories, so `isBuyOrderLegit` lives there. The PoC has no buy-order factory, so the patched `BuyOrder` constructor marks itself.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy.sol](patch/src/test/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy.sol); [test/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy_patch.sol](test/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sell_reverts_and_escrow_stays` (control, original code) | PASS: sale reverts, Alice is paid 0, the order still holds 1000, receipt stays with Alice |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `sale succeeded`; replayed sale pays Alice 1000, escrow 0, receipt owned by the buy order |
| `test_patched_sellerCanFillBuyOrder` (functionality) | PASS: a seller who is not a loan fills the buy order and is paid 1000; an unrelated transfer still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed receipt. "Go to the fix" stops on the `isBuyOrderLegit(to)` check that now lets `sellNFT` through.

## How to reproduce

```bash
cd 44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy.md
- Sherlock issue 560: https://github.com/sherlock-audit/2024-10-debita-judging/issues/560
- Receipt: https://github.com/sherlock-audit/2024-11-debita-finance-v3/blob/main/Debita-V3-Contracts/contracts/Non-Fungible-Receipts/TaxTokensReceipts/TaxTokensReceipt.sol#L98
- Buy order: https://github.com/sherlock-audit/2024-11-debita-finance-v3/blob/main/Debita-V3-Contracts/contracts/buyOrders/buyOrder.sol#L99
