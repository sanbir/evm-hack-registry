# RipIt: acceptOffer books the offerCurrency fee into the single acceptedCurrency-denominated total

> **Vulnerability classes:** vuln/locked-funds · vuln/unfair-mint · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62542-h-05-currency-validation-missing-in-listing-and-offer-reques.md -->

## Root cause

acceptOffer books the offerCurrency fee into the single acceptedCurrency-denominated totalPendingFees scalar; an attacker offer in a worthless token inflates totalPendingFees to 2F while only F of real USDC is held, so emergencyShutdown (the only fee-withdrawal path) permanently reverts and the real F of USDC fees is locked.

```solidity
            uint256 sellerAmount = price - feeAmount;

            // Update state before external calls
            totalPendingFees += feeAmount; // @> fee booked into the single acceptedCurrency-denominated scalar while it is actually collected in offerCurrency below (no offerCurrency==acceptedCurrency check) -> phantom, unbacked fees
            // External calls after state changes
            IERC20(offers[i].request.offerCurrency).transferFrom(offers[i].request.requester, offers[i].receiver, sellerAmount);
```

## Why it's exploitable here

acceptOffer books the offerCurrency fee into the single acceptedCurrency-denominated totalPendingFees scalar; an attacker offer in a worthless token inflates totalPendingFees to 2F while only F of real USDC is held, so emergencyShutdown (the only fee-withdrawal path) permanently reverts and the real F of USDC fees is locked.

## Attack path

```mermaid
flowchart TD
  S0["Build listing signature hash"]
  S1["Hash includes tokenId"]
  S2["Add offer fee to one scalar"]
  S3["Pay seller in offer currency"]
  S4["Pull fee in offer currency"]
  H["acceptOffer books the offerCurrency fee into the single acceptedCurren"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L158** — Build listing signature hash: Setup: pure helper that hashes a listing request for signature checks — unrelated to the fee-accounting bug.
2. **L162** — Hash includes tokenId: Setup: `tokenId` is one of the fields folded into the listing signature hash.
3. **L228** — Add offer fee to one scalar: Root-cause: the offer's fee (in arbitrary `offerCurrency`) is added to the single acceptedCurrency-denominated `totalPendingFees`, with no currency validation.
4. **L230** — Pay seller in offer currency: Transfers the sale amount to the seller in the buyer-chosen `offerCurrency`, which can be a worthless token.
5. **L231** — Pull fee in offer currency: Pulls the fee into the contract in `offerCurrency`, so a worthless-token fee counts toward `totalPendingFees` but holds no real value.
6. **L236** — Only fee-withdrawal path: The sole path that pays out accrued fees; it must move `totalPendingFees` worth of the real acceptedCurrency.
7. **L245** — Reset accepted currency: Would clear `acceptedCurrency` on shutdown, but the inflated `totalPendingFees` makes the preceding real-USDC transfer revert, locking the fees.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62542-h-05-currency-validation-missing-in-listing-and-offer-reques_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **acceptOffer books the offerCurrency fee into the single acceptedCurrency-denominated totalPendingFees scalar; an attacker offer in a worthle**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Reject listings and offers whose currency is not the marketplace's acceptedCurrency.**
`acceptOffer()` and `buy()` each get one check at the top of their loop: the request's currency
must equal `acceptedCurrency`, or the call reverts with the file's existing `MismatchedCurrency()`
error. Each check is written on the blank line that already stood there, so no line number moves;
the storage layout, the interface and `emergencyShutdown()` are unchanged.

```diff
             uint256 price = listings[i].request.price;
             uint256 feeAmount = (price * feeBps) / BASIS_POINTS_DENOMINATOR;
             uint256 sellerAmount = price - feeAmount;
-
+            if (listings[i].request.acceptedCurrency != acceptedCurrency) revert MismatchedCurrency(); // FIX: the listing must be priced in acceptedCurrency
             // Update state before external calls
             totalPendingFees += feeAmount;
@@
     // Reconstructed acceptOffer body carrying the VERBATIM accounting/payment lines.
-    // There is deliberately NO `offerCurrency == acceptedCurrency` check (the H-05 bug).
+    // FIX (H-05): the offer currency is now checked against `acceptedCurrency` (line 226).
     function acceptOffer(OfferParams[] calldata offers) external {
         for (uint256 i = 0; i < offers.length; i++) {
             // (signature/whitelist validation stubbed — orthogonal to this finding)
             uint256 price = offers[i].request.price;
             uint256 feeAmount = (price * feeBps) / BASIS_POINTS_DENOMINATOR;
             uint256 sellerAmount = price - feeAmount;
-
+            if (offers[i].request.offerCurrency != acceptedCurrency) revert MismatchedCurrency(); // FIX: the offer must be in acceptedCurrency
             // Update state before external calls
             totalPendingFees += feeAmount; // @> fee booked into the single acceptedCurrency-denominated scalar while it is actually collected in offerCurrency below (no offerCurrency==acceptedCurrency check) -> phantom, unbacked fees
```

**Why it stops the exploit.** The attack needs a second offer, denominated in a worthless token,
to add a 1,000 USDC fee to `totalPendingFees` that the contract never receives in USDC. With the
fix that offer reverts with `MismatchedCurrency()` before the fee is booked, and the revert unwinds
`run()`: nothing is booked or locked and the LOCKED-USDC marker is never minted. Every fee that
reaches `totalPendingFees` is now paid in `acceptedCurrency`, so `emergencyShutdown()` always holds
enough to pay it out. After a shutdown sets `acceptedCurrency` to `address(0)`, no offer or listing
matches it any more, so trades stop as the shutdown intends.

**Provenance.** Pashov Audit Group's recommendation for H-05: check that the currency in both
`ListingRequest` and `OfferRequest` matches `acceptedCurrency` before executing. RipIt marked the
finding Resolved (fixes review commit `2c22ac3` of `ripdotfun/rip-it-core`), but that repository
is private, so the shipped diff could not be read; the patch implements the recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62542-h-05-currency-validation-missing-in-listing-and-offer-reques.sol](patch/src/test/62542-h-05-currency-validation-missing-in-listing-and-offer-reques.sol);
[test/62542-h-05-currency-validation-missing-in-listing-and-offer-reques_patch.sol](test/62542-h-05-currency-validation-missing-in-listing-and-offer-reques_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62542-h-05-currency-validation-missing-in-listing-and-offer-reques_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_phantomFee_locksRealFees` (control, original code) | PASS: `totalPendingFees` is 2,000 USDC against 1,000 USDC held; `emergencyShutdown()` reverts and the 1,000 USDC of fees stay locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MismatchedCurrency()`; no fee booked, nothing locked, no marker minted |
| `test_patched_feesStayWithdrawableAfterAttackOffer` (attack steps one by one) | PASS: the USDC offer books a backed 1,000 USDC fee, the WORTH offer reverts, `emergencyShutdown()` pays the fee receiver 1,000 USDC, and offers revert after shutdown |
| `test_patched_buyWithAcceptedCurrencyStillWorks` (buy still works) | PASS: a USDC listing pays the seller 39,000 USDC and books a withdrawable 1,000 USDC fee; a listing in another token reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `acceptOffer()`. "Go to the fix" stops on the currency check that
rejects the worthless-token offer.
