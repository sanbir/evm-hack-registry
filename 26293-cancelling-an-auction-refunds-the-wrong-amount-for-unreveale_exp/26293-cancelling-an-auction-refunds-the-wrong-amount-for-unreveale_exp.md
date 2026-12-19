# Cancelling an auction refunds 100 of a 5,000 unrevealed offer and keeps 4,900

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/dos/frozen-funds
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale.md -->
<!-- date: 2024-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The offeror locked 5,000 and is refunded 100. 4,900 stays in the auction |
| **Vulnerable contract** | `CancelAuction26293.cancel` (reduction of the Term auction cancel loop) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The unrevealed-offer refund reads `sortedOffers[i].amount` |

## TL;DR

Cancel walks `unrevealedOffers` and refunds `sortedOffers[i].amount`. The offeror locked 5,000. The revealed offer at index 0 is 100. Cancel pays 100 and leaves 4,900 in the contract. The index is inside `sortedOffers`, so the call does not revert. It just pays the wrong number. Refunding `unrevealedOffers[i].amount` returns all 5,000.

## Background

Sigma Prime, Term Finance term1. The cancel path returns funds for offers that were never revealed. The loop index is the unrevealed-offer index, but the amount argument is taken from `sortedOffers`. If that index is past the end of `sortedOffers` the transaction reverts and every refund in the batch fails. If it is in range, the revealed offer's amount is what the unrevealed offeror receives. The retest of commit `e883f0e` switched the argument to `unrevealedOffers[i].amount`.

This reduction shows the in-range case, which is the one with a wrong payment rather than a revert. Cancel is the admin action the report describes. The admin is not stealing. The code pays the wrong figure on an ordinary cancel.

## The vulnerable code

```solidity
for (uint256 i = 0; i < count; i++) {
    // @> VULN: sortedOffers[i].amount is refunded. The unrevealed offer's own amount is not.
    refunded = _pay(unrevealedOfferor[i], sortedAmount[i]);
}
```

The report's snippet is the same shape: `unlockOfferPartial(unrevealedOffers[i].id, unrevealedOffers[i].offeror, sortedOffers[i].amount)`.

## Root cause

Two arrays are indexed by the same `i` as if they were the same list. They are not. `sortedOffers[i]` is a different offer from `unrevealedOffers[i]`.

## Preconditions

- An unrevealed offer of 5,000 is locked in the auction.
- A revealed offer at the same index has amount 100, so the read does not run off the array.
- Someone calls cancel. In the protocol that caller is the admin. The amounts do not depend on the admin being malicious.

## Attack walkthrough

1. The auction holds 5,000 ([output.txt:9](output.txt)).
2. Cancel refunds 100 ([output.txt:11](output.txt)).
3. 4,900 remains in the auction ([output.txt:13](output.txt)).
4. Control refunds the unrevealed amount, 5,000 ([output.txt:15](output.txt)), and the control auction is empty ([output.txt:17](output.txt)).
5. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    lock["Unrevealed offer locks 5000"] --> cancel["Cancel indexes sortedOffers with the same i"]
    cancel --> pay["Offeror is paid the revealed amount of 100"]
    pay --> stuck["4900 stays in the auction"]
    stuck --> ctrl["Control pays unrevealedOffers amount and returns 5000"]
```

## Impact

The offeror is short 4,900 purchase tokens. Those tokens sit in the auction with the offer already cleared. The control cancel returns the full 5,000.

## Remediation

Pass `unrevealedOffers[i].amount` to the refund. Do not index `sortedOffers` with the unrevealed-offer index.

## Fix

**Refund the unrevealed offer's own amount.** `cancel` passes `unrevealedAmount[i]` to `_pay` instead of `sortedAmount[i]`. That is the only change: the storage layout, the interface, `_pay`, and `CancelAuctionFixed26293` are as before. This is the argument [TermAuction.cancelAuction](https://github.com/term-finance/term-finance-contracts/blob/main/contracts/TermAuction.sol) passes for an unrevealed offer (`unrevealedOffers[i].amount`).

```diff
     function cancel() external returns (uint256 refunded) {
         for (uint256 i = 0; i < count; i++) {
-            // @> VULN: sortedOffers[i].amount is refunded. The unrevealed offer's own amount is not.
-            refunded = _pay(unrevealedOfferor[i], sortedAmount[i]);
+            // FIX: refund the unrevealed offer's own amount, not sortedOffers[i].amount.
+            refunded = _pay(unrevealedOfferor[i], unrevealedAmount[i]);
         }
     }
```

**Why it stops the exploit.** The run locks 5,000 and records a revealed amount of 100 at the same index. `cancel` used to transfer 100 and leave 4,900 in the auction. It now transfers 5,000. The run then requires `refunded == 100`, which fails with `refunded`, and the whole run is rolled back, so the 4,900 does not stay in the auction. The same inputs, without that check, return 5,000 to the offeror and leave 0 in the auction.

**Provenance.** Sigma Prime TRM-03 says the cancel loop must pass `unrevealedOffers[i].amount`. The report's resolution says a retest of commit `e883f0e` confirmed that. That hash is not in the public [term-finance-contracts](https://github.com/term-finance/term-finance-contracts) history, which starts at the 2023-10-17 import `7951c5b`; that import already passes `unrevealedOffers[i].amount` in `cancelAuction` and `completeAuction`. The patch is that one-argument change in this reduction. `CancelAuctionFixed26293` is left as the existing control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale.sol](patch/src/test/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale.sol);
[test/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale_patch.sol](test/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale_patch.sol)
runs the same `Exploit` against it.

```bash
cd 26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrong_refund` (control, original code) | PASS: parked 5000e18, refunded 100e18, stuck 4900e18, control refund 5000e18, control left 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `refunded`; the same inputs then refund 5000e18 and leave 0 in the auction |
| `test_patched_cancelRefundsUnrevealedAmount` (functionality) | PASS: matching amounts refund 5000e18 and empty the auction; an unrevealed amount of 2500e18 against a revealed 100e18 refunds 2500e18 and leaves 2500e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed cancel. "Go to the fix" stops on the `_pay` call that now passes `unrevealedAmount[i]`.

## How to reproduce

```bash
cd 26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale_exp
forge test -vv
```

## Sources

- AuditVault finding: [26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale](https://github.com/Auditware/AuditVault/blob/main/findings/26293-cancelling-an-auction-refunds-the-wrong-amount-for-unreveale.md)
- Sigma Prime, Term Finance term1 review: https://github.com/sigp/public-audits/blob/master/term-finance/term1/review.pdf
