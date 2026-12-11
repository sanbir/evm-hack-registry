# Coded Estate — long-term cancel refunds USDC for a junk booking

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/missing-validation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l.md -->
<!-- date: 2024-10 -->

## Key info

| | |
|---|---|
| **Protocol** | Coded Estate |
| **Finding** | Code4rena, October 2024, AuditVault 45191 |
| **Vulnerable code** | `cancelreservationbeforeapprovalforlongterm` pays `longterm_rental.denom` |
| **Harm** | A 1000 useless-coin booking is refunded as 1000 USDC. The other users' 10000 USDC falls to 9000. |
| **Chain** | local synthetic (audited CosmWasm rule, modeled in Solidity) |

## TL;DR

Short-term and long-term rentals share one `rentals` vector. `rental_type` is stored and never checked. The long-term cancel matches the caller and the dates, reads `deposit_amount` from that row, and sends `token.longterm_rental.denom`.

The report's numbers: one day at 1000 useless-coin, contract already holding 10000 USDC. Cancel pays 1000 USDC. The control cancel pays the booked denom and leaves the 10000 USDC in place.

## The vulnerable code

```solidity
address denom = longTerm.denom;
// @> VULN: the short-term deposit is refunded in the long-term denom.
Coin(denom).transfer(msg.sender, amount);
accounted[denom] -= amount;
```

`amount` is the short-term `deposit_amount`. The fair cancel uses `item.denom`.

## Root cause

The two listing denoms are independent, but every cancel path indexes the shared vector by sender and period only. The long-term function then hardcodes the long-term denom for the bank send.

## Preconditions

The attacker owns a property and can list both rental types. The contract holds USDC deposited by other users. The short-term price for the chosen period equals the USDC amount they want out. Here that amount is 1000. No second block.

## Attack walkthrough

1. List the short term in useless coin at 1000 per day.
2. List the long term in USDC.
3. Reserve one day, start `1700000000`, end one day later. Pay 1000 junk.
4. The contract now holds that junk and still holds 10000 USDC.
5. Call the long-term cancel with the same dates.
6. The transfer denom is USDC and the amount is 1000.
7. The caller holds 1000 USDC. The contract's USDC is 9000. The junk was not returned.

Control `cancelInBookedDenom` returns the 1000 junk and leaves USDC at 10000.

## Diagrams

```mermaid
flowchart TD
    A["Short listing is 1000 junk per day"] --> B["Long listing denom is USDC"]
    B --> C["Reserve one day and pay 1000 junk"]
    C --> D["VULN: long-term cancel sends USDC"]
    D --> E["Caller receives 1000 USDC"]
    E --> F["Other users' USDC falls from 10000 to 9000"]
```

## Impact

The caller pays 1000 of the cheap token and receives 1000 USDC that other users had deposited. The fair refund is 1000 of the cheap token, and the 10000 USDC stays.

## Remediation

Branch on `rental_type` and refund `item.denom`, not the long-term listing's denom.

## Fix

**Make the long-term cancel match only long-term rentals.** `cancelReservationBeforeApprovalForLongTerm`
now also requires `item.rentalType` (true = long-term) when it looks up the caller's booking, as the
finding recommends. Nothing else changes: the storage layout, the interface and the type-agnostic
`cancelInBookedDenom` stay as they were.

```diff
         for (uint256 i = 0; i < count; i++) {
             Rental memory item = rentals[i];
-            if (item.tenant == msg.sender && item.startTime == startTime && item.endTime == endTime) {
+            if (item.tenant == msg.sender && item.startTime == startTime && item.endTime == endTime && item.rentalType) { // FIX: long-term rentals only
                 position = i;
                 amount = item.depositAmount;
             }
         }
         require(position != type(uint256).max, "not reserved");
         rentals[position] = rentals[count - 1];
         rentals.pop();
         address denom = longTerm.denom;
-        // @> VULN: the short-term deposit is refunded in the long-term denom.
+        // FIX: only long-term rentals reach here, so this is the denom they were paid in.
         Coin(denom).transfer(msg.sender, amount);
         accounted[denom] -= amount;
```

**Why it stops the exploit.** The attack cancels a short-term booking (1000 useless coin,
`rentalType` false) through the long-term function, which pays `longTerm.denom`. With the fix the
lookup skips that booking, so `position` stays unset and the call reverts with `not reserved`. No
USDC is sent: the attacker ends with 0 USDC and the contract keeps the other users' 10000 USDC. A
genuine long-term rental is still found and refunded in the long-term denom it was paid in.

**Provenance.** The finding's Recommended Mitigation is to use the `rental_type` flag to tell the
rental types apart and enforce each function's type. Coded Estate confirmed the issue and replied
"We check rental types at every functions related rental logics"
([issue #7](https://github.com/code-423n4/2024-10-coded-estate-findings/issues/7)); no fix commit is
public, so the patch applies that check to the long-term cancel of this PoC's Solidity model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l.sol](patch/src/test/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l.sol);
[test/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l_patch.sol](test/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_long_cancel_refunds_usdc_for_a_junk_booking` (control, original code) | PASS: attacker receives 1000 USDC, contract USDC falls from 10000 to 9000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not reserved`; attacker 0 USDC, contract keeps 10000 USDC |
| `test_patched_shortTermBookingRefundedInBookedDenom` (functionality) | PASS: the long-term cancel refuses the short-term booking; `cancelInBookedDenom` refunds the 1000 useless coin, USDC untouched |
| `test_patched_longTermCancelStillRefundsLongTermRental` (functionality) | PASS: a long-term rental of 1000 USDC is cancelled and refunded in USDC, the users' 10000 USDC stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the booking lookup that now skips
the short-term rental.

## How to reproduce

```bash
cd 45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l.md
- Code4rena report: https://code4rena.com/reports/2024-10-coded-estate
