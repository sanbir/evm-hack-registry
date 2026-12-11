# Index Fun: the seller pays the buyer's trade fee on a token swap

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s.md -->
<!-- date: 2025-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Seller receives 594 of a 600 price. The 6 buyer fee is taken from the seller |
| **Vulnerable contract** | `MarketController._executeTokenSwap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Buyer fee subtracted from the seller's proceeds instead of charged on top |

## TL;DR

`_executeTokenSwap` computes the buyer's fee and sets `netPayment = paymentAmount - tradeFee`. A sale of 1,000 tokens at price 6,000 / 10,000 is a 600 payment. The default 100 bps fee is 6. The seller receives 594 and the buyer pays 600, not 606. JIT minting charges that 6 as an extra transfer. The control pays the seller 600 and still sends 6 to the treasury, which spends the buyer's full 606 deposit.

## Background

Sherlock's October 2025 Index Fun order-book contest, issue 60 (H-1), reported by curly11 and many others. The same subtraction is in `_executeAgainstMatcher`. The sponsor fixed it by deleting `netPayment` and transferring `paymentAmount` to the seller, matching `_executeJITMinting`.

## The vulnerable code

```solidity
paymentAmount = (fillAmount * price) / 10000;
tradeFee = (paymentAmount * buyerFeeRate) / 10000;
// @> VULN: the buyer's trade fee is deducted from the seller's proceeds instead of charged on top
uint256 net = paymentAmount - tradeFee;
```

The fee rate here is the default `tradeFeeRate` of 100. No admin call is required. A custom rate only scales the same subtraction.

## Root cause

The token-swap settlement treats the fee as a slice of the seller's price. The JIT path treats it as an additional debit of the buyer. Sellers who already hold outcome tokens, which is the token-swap path, are paid less than the price they listed by exactly the buyer's fee.

## Preconditions

- The fill is 1,000 tokens at price 6,000, so the payment is 600.
- The buyer fee rate is 100 bps. The fee is 6.
- The buyer has 606 deposited, which would cover the fair cost. The swap only spends 600.

## Attack walkthrough

1. The market is configured with the 100 bps default.
2. The buyer deposits 606.
3. Payment is 600 and the fee is 6.
4. `netPayment` is stored as 594. The fair seller amount is 600 and the fair buyer cost is 606.
5. The treasury receives 6 and the seller receives 594. Six of the deposit is unspent.
6. The control transfers 600 to the seller and 6 to the treasury, and the deposit is fully spent.

## Diagrams

```mermaid
flowchart TD
    A["1000 tokens at price 6000 is a 600 payment"] --> B["Default 100 bps fee is 6"]
    B --> C["VULN sets the seller payment to 600 minus 6"]
    C --> D["Seller receives 594 and the treasury receives 6"]
    D --> E["Buyer paid 600. The fair cost was 606"]
    B --> F["Control transfers 600 to the seller and 6 more from the buyer"]
    F --> G["Seller receives 600 and the 606 deposit is spent"]
```

## Impact

The seller receives 594 USDC on a 600 USDC price. The 6 USDC difference is the buyer's trade fee, paid out of the seller's proceeds. The buyer spends 600 instead of 606. The treasury still receives its 6. The control pays the seller the full 600 and charges the fee on top.

## Remediation

Transfer `paymentAmount` to the seller and transfer `tradeFee` from the buyer to the treasury as a separate debit, which is the JIT minting order and the fix described on issue 60.

## Fix

**Pay the seller the full price and charge the buyer's fee on top.** In `_executeTokenSwap` the
seller's amount `net` is now `paymentAmount` instead of `paymentAmount - tradeFee`. The fee is
still computed from the buyer's rate and transferred from the buyer to the treasury on its own,
as `_executeJITMinting` does. Nothing else changes: the storage layout (including the stored
`netPayment`, which now holds the full price) and the interface are as before.

```diff
         paymentAmount = (fillAmount * price) / FEE_DENOMINATOR;
         uint256 buyerFeeRate = tradeFeeRate;
         tradeFee = (paymentAmount * buyerFeeRate) / FEE_DENOMINATOR;
-        // @> VULN: the buyer's trade fee is deducted from the seller's proceeds instead of charged on top
-        uint256 net = paymentAmount - tradeFee;
+        // FIX: the seller is paid the full price; the buyer's fee is a separate debit to the treasury
+        uint256 net = paymentAmount;
         netPayment = net;
         fairSeller = paymentAmount;
         fairBuyerCost = paymentAmount + tradeFee;
```

**Why it stops the exploit.** The harm is the seller's 6 shortfall: on a 600 payment with the
default 100 bps fee the vulnerable code pays the seller 594 and the buyer spends only 600. With
the fix `netPayment` is 600, the treasury still receives its 6 and the seller receives 600, so
the buyer's whole 606 deposit is spent. The run's check that the seller got the short 594
(`require(market.netPayment() == 594 ether, "net")`) reverts with `net` and the whole run is
rolled back. Settling the same swap on the patched controller afterwards pays the seller 600 and
the treasury 6 and leaves 0 of the 606 deposit. A buyer who deposits only the 600 price can no
longer complete the swap: the settlement reverts instead of short-paying the seller.

**Provenance.** The mitigation in Sherlock
[issue 60](https://github.com/sherlock-audit/2025-10-index-fun-order-book-contest-judging/issues/60):
drop `netPayment = paymentAmount - tradeFee` and transfer `paymentAmount` to the seller, with
`tradeFee` charged to the buyer as a separate transfer. Sherlock records that the protocol fixed
the issue in `index-fun/orderbook-solidity` PR 51. That repository is not public, so the shipped
diff could not be checked; the statement under Background that the sponsor deleted `netPayment`
describes the recommendation, not a diff we could read. This model keeps `netPayment` as a stored
value that the run checks, so the patch sets it to the full payment instead of deleting it. Only
`_executeTokenSwap` is modelled here; the real contract needs the same change in both branches
of `_executeAgainstMatcher`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s.sol](patch/src/test/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s.sol);
[test/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s_patch.sol](test/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_seller_receives_594_of_600` (control, original code) | PASS: seller 594, treasury 6, shortfall 6 against the 600 price |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `net`; seller and treasury hold 0; the same swap then pays the seller 600 and the treasury 6, deposit left 0 |
| `test_patched_swapPaysSellerFullPriceAndChargesFeeOnTop` (functionality) | PASS: for 600/6, 1,000/10 and 1/0.01 the seller gets the full payment, the treasury the fee, and the buyer is debited both |
| `test_patched_buyerMustCoverFeeOnTop` (functionality) | PASS: a 600 deposit for a 600 swap with a 6 fee reverts; the seller is never paid less than the price |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed controller. "Go to the fix" stops where `netPayment` stores the full
600 payment.

## How to reproduce

```bash
cd 63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s_exp
forge test -vv
```

`test_exploit_seller_receives_594_of_600` asserts a 594 seller balance, a 6 treasury balance, and a 6 shortfall against 600. `test_control_seller_receives_full_payment` asserts a 600 seller balance and an empty buyer deposit. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63700-h-1-seller-pays-buyers-trade-fee-in-token-swaps-leading-to-s.md
- Sherlock issue 60: https://github.com/sherlock-audit/2025-10-index-fun-order-book-contest-judging/issues/60
- Blamed lines: https://github.com/sherlock-audit/2025-10-index-fun-order-book-contest/blob/main/orderbook-solidity/src/Market/MarketController.sol#L911-L914
