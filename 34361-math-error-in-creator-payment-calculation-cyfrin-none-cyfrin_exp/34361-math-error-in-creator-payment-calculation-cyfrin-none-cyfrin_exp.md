# Tunnl: creator payment divides by the creator fee

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/missing-check

> **Reproduction:** local synthetic. `sendFunctionsRequest` uses the audited divisor. No fork and no warp.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin.md -->
<!-- date: 2024-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Tunnl |
| **Finding** | Cyfrin, AuditVault 34361 |
| **Vulnerable code** | `TunnlTwitterOffers.sendFunctionsRequest` |
| **Harm** | Creator is paid 91,666,666 USDC. The fair offer is 100,000,000 USDC. |
| **Chain** | local synthetic |

## TL;DR

The advertiser's locked amount is `maxOffer * (1 + advertiserFee) + flatFee`. With a 100,000,000 offer, a 1000 bp advertiser fee, and no flat fee, that lock is 110,000,000. `sendFunctionsRequest` backs the fee out with `creatorFeePercentageBP` (2000) instead of `advertiserFeePercentageBP` (1000). The relayed maximum, which is paid in full, is 91,666,666. The fair payment is 100,000,000. The creator is short 8,333,334 USDC. The control divides by the advertiser fee and pays 100,000,000.

## The vulnerable code

```solidity
// @> VULN: divisor is creatorFeePercentageBP. It must be advertiserFeePercentageBP, so the creator is paid 91666666 instead of 100000000
maxCreatorPayment = uint256((s_offers[offerId].maxValueUsdc - s_offers[offerId].flatFeeUsdc) * 10000) / uint256(10000 + s_config.creatorFeePercentageBP);
// FIX: / uint256(10000 + s_offers[offerId].advertiserFeePercentageBP)
```

The audited expression is the one in the report: `(maxValueUsdc - flatFeeUsdc) * 10000 / (10000 + creatorFeePercentageBP)`. The fix the report gives is to divide by `10000 + advertiserFeePercentageBP` stored on the offer.

## Root cause

`maxValueUsdc` was inflated with the advertiser fee. Undoing that inflation with a different fee cannot recover the offer. 2000 bp is larger than 1000 bp, so the result is smaller than the offer and `fulfillRequest` does not hit `Exceeds max`. The nodes relay this maximum and the creator is paid that number, not a separate performance amount.

## Preconditions

An offer is open. `flatFeeUsdc` is 0. `maxValueUsdc` is 110,000,000. `advertiserFeePercentageBP` is 1000. `creatorFeePercentageBP` is 2000. The offer contract holds 110,000,000 USDC. No time lock is required for this payout; `run()` does not warp.

## Attack walkthrough

1. Config is creator fee 2000 bp, advertiser fee 1000 bp. The offer stores `maxValueUsdc = 110000000`.
2. `sendFunctionsRequest` computes `(110000000 - 0) * 10000 / (10000 + 2000) = 91666666`.
3. That 91,666,666 is packed into the request argument and paid to the creator.
4. The fair figure is `(110000000) * 10000 / (10000 + 1000) = 100000000`.
5. The creator's balance is 91,666,666. The offer contract keeps 18,333,334 instead of the 10,000,000 advertiser fee.

The control uses the advertiser fee as the divisor. The quoted payment and the creator's balance are both 100,000,000. 10,000,000 remains in the offer contract.

## Diagrams

```mermaid
flowchart TD
    A["Offer is 100000000 and advertiser fee is 1000 bp"] --> B["maxValueUsdc locked is 110000000"]
    B --> C["VULN: divide by 10000 plus creator fee 2000 bp"]
    C --> D["Relayed maximum is 91666666"]
    D --> E["Creator is paid 91666666"]
    E --> F["Fair payment is 100000000. Shortfall is 8333334"]
```

## Impact

The creator is paid 91,666,666 USDC for an offer of 100,000,000 USDC. 8,333,334 USDC of the offer stays in the contract. Every payout that uses this formula is short by the same ratio whenever the creator fee is above the advertiser fee. The other direction, a creator fee below the advertiser fee, makes the relayed amount exceed the offer and `Exceeds max` reverts the payout.

## Remediation

Divide `(maxValueUsdc - flatFeeUsdc) * 10000` by `10000 + advertiserFeePercentageBP` from the offer, not by `10000 + creatorFeePercentageBP`.

## Fix

**Back out the creator payment with the offer's advertiser fee.** `sendFunctionsRequest` divides
`(maxValueUsdc - flatFeeUsdc) * 10000` by `10000 + s_offers[offerId].advertiserFeePercentageBP`,
the fee `maxValueUsdc` was grossed up with, instead of `10000 + s_config.creatorFeePercentageBP`.
That divisor is the only code change; the two comments around it are reworded. Storage layout,
interface and line numbers are unchanged.

```diff
     function sendFunctionsRequest(uint256 offerId) external virtual returns (uint256 maxCreatorPayment) {
-        // @> VULN: divisor is creatorFeePercentageBP. It must be advertiserFeePercentageBP, so the creator is paid 91666666 instead of 100000000
-        maxCreatorPayment = uint256((s_offers[offerId].maxValueUsdc - s_offers[offerId].flatFeeUsdc) * 10000) / uint256(10000 + s_config.creatorFeePercentageBP);
-        // FIX: / uint256(10000 + s_offers[offerId].advertiserFeePercentageBP)
+        // FIX: back out the fee maxValueUsdc was grossed up with: the offer's own advertiserFeePercentageBP
+        maxCreatorPayment = uint256((s_offers[offerId].maxValueUsdc - s_offers[offerId].flatFeeUsdc) * 10000) / uint256(10000 + s_offers[offerId].advertiserFeePercentageBP);
+        // was: / uint256(10000 + s_config.creatorFeePercentageBP), which paid 91666666 instead of 100000000
```

**Why it stops the exploit.** The harm is the short relayed maximum: `110000000 * 10000 / 12000 =
91666666`, paid to the creator in full. With the fix the same offer gives `110000000 * 10000 / 11000
= 100000000`, the offer itself. The run's check that it got the short quote (`require(quoted ==
WRONG)`) reverts with `relayed maximum` and the run is rolled back. Settling the same offer again
on the patched contract pays the creator 100000000 USDC and leaves exactly the 10000000 advertiser
fee in the contract. Using the fee stored on the offer, not the config, also keeps the payout right
when the config fee changes after the offer was created.

**Provenance.** Cyfrin's Recommended Mitigation in the
[Tunnl v2.0 report](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports/2024-07-01-cyfrin-tunnl-v2.0.pdf):
divide by `10000 + s_offers[offerId].advertiserFeePercentageBP`. Tunnl reports the fix in
[PR 37](https://github.com/tunnl-io/Tunnl-Contracts/pull/37/files) and Cyfrin marked it verified,
but that repository is not public, so the shipped diff could not be read. The patch applies the
recommended one-line change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin.sol](patch/src/test/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin.sol);
[test/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin_patch.sol](test/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_creator_is_paid_the_wrong_amount` (control, original code) | PASS: paid 91666666, fair 100000000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `relayed maximum`; the same offer then pays the creator 100000000 and leaves 10000000 in the contract |
| `test_patched_creatorPaidOfferForAnyFees` (functionality) | PASS: with a 5 USDC flat fee and a creator fee below the advertiser fee the creator gets the 100000000 offer; after the config's advertiser fee changes, an offer grossed up at 1000 bp still pays its 50000000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the division that now uses the
offer's advertiser fee.

## How to reproduce

```bash
cd 34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin_exp
forge test -vv
```

The forge log shows `paid: 91666666` and `fair: 100000000`. The control log shows `control paid: 100000000`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-07-01-cyfrin-tunnl-v2.0.md
- Fix: https://github.com/tunnl-io/Tunnl-Contracts/pull/37/files
