# Term Finance — a rollover bid at uint256 max sticks 1000 purchase tokens

> **Vulnerability classes:** vuln/arithmetic/overflow · vuln/logic/price-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Term Finance auctions |
| **Finding** | Sigma Prime term1, AuditVault 26295 |
| **Vulnerable code** | `TermAuction._fillRevealedBidsForAuctionClearing` |
| **Harm** | Clearing reverts and 1000 PURCH stays in the auction |
| **Chain** | local synthetic |

## TL;DR

A rollover bid is submitted at 120. The fill step overwrites `bidPriceRevealed` with `type(uint256).max`. Clearing averages that price with an offer of 100. The addition overflows and the auction reverts, so the 1000 purchase tokens are not paid out. The control keeps the submitted 120, clears at 110, and pays the 1000 to the bidder.

## The vulnerable code

```solidity
if (bid.isRollover) {
    // @> VULN: the submitted rollover price is replaced with the maximum uint256
    bid.bidPriceRevealed = type(uint256).max;
}
```

The clearing line that then reverts is `(offerPrice + bidPrice) / 2`.

## Root cause

Rollover bids already carry a revealed price. Replacing it with the maximum uint256 makes any later sum with another price overflow under Solidity 0.8. The auction that contains the rollover cannot complete.

## Preconditions

The bid is marked rollover and was submitted at 120. The opposing offer is 100. The auction holds 1000e18 purchase tokens that a successful clear would transfer to the bidder.

## Attack walkthrough

1. 1000e18 is minted into the auction.
2. Fill replaces 120 with `type(uint256).max`.
3. Clear adds 100 to that maximum and reverts.
4. The auction still holds 1000e18. The bidder holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Rollover bid submitted at 120"] --> B["VULN: fill stores uint256 max"]
    B --> C["Clear adds 100 to the maximum"]
    C --> D["The addition overflows and reverts"]
    D --> E["1000 purchase tokens stay in the auction"]
```

## Impact

The 1000e18 purchase tokens cannot leave the auction while the rollover bid is in the clearing set. The control keeps price 120, sets the clearing price to 110, and pays the bidder the 1000e18.

## Remediation

Keep the submitted rollover price. Sigma Prime records the fix in PR 681.

## Fix

**Keep the rollover bid's submitted price.** The rollover branch of `_fillRevealedBidsForAuctionClearing` no longer assigns `type(uint256).max`. It requires the submitted price not to be that maximum, then returns the bid. The selector, the storage layout, and `TermAuctionFixed` are unchanged.

```diff
     function _fillRevealedBidsForAuctionClearing(Bid memory bid) public pure returns (Bid memory) {
         if (bid.isRollover) {
-            // @> VULN: the submitted rollover price is replaced with the maximum uint256
-            bid.bidPriceRevealed = type(uint256).max;
+            // FIX: keep the submitted price. uint256 max overflows the clearing average.
+            require(bid.bidPriceRevealed != type(uint256).max, "rollover price");
         }
         return bid;
     }
```

**Why it stops the exploit.** The run fills a rollover submitted at 120 and then requires the filled price to be `type(uint256).max`. The branch now leaves the price at 120, so that require reverts with `price is max` and the mint of 1000e18 is rolled back. The auction's purchase-token balance is 0 and the bidder's is 0. The same auction, asked again, returns 120 for that rollover. An honest clear of offer 100 against 120 sets the clearing price to 110 and pays the bidder 1000e18.

**Provenance.** Sigma Prime TRM-05 records the finding as resolved in PR 681 ([report](https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf)). The public [term-finance-contracts](https://github.com/term-finance/term-finance-contracts/blob/main/contracts/TermAuctionBidLocker.sol) history does not contain that PR or the audited commit `e57734f`. The shipped `_fillRevealedBidsForAuctionClearing` copies `bid.bidPriceRevealed` through `_truncateBidStruct` and does not assign `type(uint256).max`. `TermAuctionFixed` in this file is that return-unchanged behavior and is left as it was. An identity return is deleted by via-IR in this project, so the patched `TermAuction` also reverts when the submitted rollover price is already `type(uint256).max`. A price of 120 passes. A submitted maximum would have been kept by the shipped copy and can still overflow the average; here it reverts at fill with `rollover price`.

**Verified with Foundry.** The patched copy is [patch/src/test/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma.sol](patch/src/test/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma.sol). [test/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma_patch.sol](test/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma_patch.sol) runs the same `Exploit` against it.

```bash
cd 26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rollover_clear_reverts_and_tokens_stay` (control, original code) | PASS: auction keeps 1000e18, bidder holds 0, `cleared` is false |
| `test_control_submitted_price_clears_and_pays` (control, `TermAuctionFixed`) | PASS: filled price 120, clearing price 110, bidder receives 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `price is max`; auction balance 0; a later fill returns 120 |
| `test_patched_rolloverClearsAtSubmittedPrice` (functionality) | PASS: clearing price 110, bidder receives 1000e18; a rollover at `uint256` max reverts with `rollover price` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed auction. "Go to the fix" stops on the require that keeps the submitted 120.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/26295-rollover-bids-are-set-to-maximum-price-causing-reverts-sigma.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf
- Audited commit: term-finance `e57734f`
