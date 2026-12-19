# Satori royalties — a 10001 purchase reverts and the NFT stays put

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/arithmetic/rounding · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Satori Sports token royalties |
| **Finding** | Sigma Prime, AuditVault 19564 |
| **Vulnerable code** | `TokenRoyaltiesHandler.purchased` |
| **Harm** | 10001 PAY stays in the handler and token 1 is not delivered |
| **Chain** | local synthetic |

## TL;DR

`purchased` splits `purchaseCost` across royalty receivers with `bps * cost / 10000`, then requires the sum to equal `purchaseCost` exactly. Two 5000 bps legs of a 10001 cost each round down to 5000. The sum is 10000, the equality reverts, and the NFT transfer never runs. The 10001 payment remains in the handler. The control uses `purchaseCost >= totalPaid`, delivers the NFT, and pays 5000 to each receiver, leaving 1 unit of rounding dust.

## The vulnerable code

```solidity
uint256 owed = bps[i] * purchaseCost / 10000;
paid += owed;
royalties.recordRoyalties(entities[i], owed);
// @> VULN: rounded legs sum to 10000, so == 10001 reverts and the NFT is not delivered
require(paid == purchaseCost, "Royalties payment not calculated correctly");
```

The control replaces the check with `require(purchaseCost >= paid)`.

## Root cause

Integer division rounds each royalty leg down. The legs are not required to sum back to the payment, but the function demands that they do. Any cost that is not a multiple of the basis-point denominator fails the purchase after the payment has already been taken into the handler.

## Preconditions

The royalty configuration is two entities at 5000 bps each. The purchase cost is 10001. The payment sits in the handler and the NFT is still owned by the handler. No special role is required.

## Attack walkthrough

1. 10001 PAY is minted into the handler.
2. `purchased(1, 10001)` computes 5000 and 5000.
3. `require(10000 == 10001)` reverts.
4. The NFT owner is still the handler. The caught call leaves the 10001 in place.

## Diagrams

```mermaid
flowchart TD
    A["Pay 10001 into the handler"] --> B["Two 5000 bps legs each round to 5000"]
    B --> C["totalPaid is 10000"]
    C --> D["VULN: 10000 == 10001 reverts"]
    D --> E["NFT stays with the handler"]
    E --> F["10001 PAY stays in the handler"]
```

## Impact

The buyer paid 10001 and does not receive the NFT. Those 10001 units remain in the handler. The same purchase under `>=` delivers the NFT and pays 5000 to each royalty receiver.

## Remediation

Replace the strict equality with `require(purchaseCost >= totalPaid)`, as the report recommends. Satori fixed the split on commit `923c35b` by moving the basis-point division to the UI.

## Fix

**Accept a rounded royalty total that does not exceed the payment.** `purchased` replaces `require(paid == purchaseCost)` with `require(purchaseCost >= paid)`. That is the only change: the storage layout and the external interface stay the same. `TokenRoyaltiesHandlerFixed` is unchanged.

```diff
         totalPaid = paid;
-        // @> VULN: rounded legs sum to 10000, so == 10001 reverts and the NFT is not delivered
-        require(paid == purchaseCost, "Royalties payment not calculated correctly");
+        // FIX: rounding may drop a unit; accept a total that does not exceed the payment
+        require(purchaseCost >= paid, "Royalties payment not calculated correctly");
         nft.transfer(buyer, tokenId);
         delivered = true;
```

**Why it stops the exploit.** Two 5000 bps legs of a 10001 cost still round to 5000 + 5000. `10001 >= 10000` passes, so `nft.transfer` sends token 1 to the buyer and `delivered` is set. `Exploit.run` then hits `require(!ok, "buy should revert")` and the whole run reverts. The mint of 10001 and the delivery both roll back: the handler's PAY balance is 0 and token 1 is back with the handler. Calling `purchased(1, 10001)` directly delivers token 1, records 5000 for each receiver, and stores `totalPaid` 10000. This handler records royalties and does not transfer PAY, so that direct call leaves the 10001 in the handler. An even cost of 10000 still splits into 5000 + 5000 and delivers token 2.

**Provenance.** Sigma Prime SAT-01 recommends `require(purchaseCost >= totalPaid, "Royalties payment not calculated correctly")` ([review PDF](https://github.com/sigp/public-audits/blob/master/reports/satori-sports/satori-sports-token-royalties/review.pdf)). The resolution says Satori moved the basis-point division to the UI on commit `923c35b` (review commit `a5022db`, retest `6581910`). That commit is not in a public repository. This synthetic still divides `bps * purchaseCost / 10000` on-chain, so the patch applies the recommended inequality to `paid`, which was just stored in `totalPaid`. The control contract already uses that inequality and also transfers each leg; it is left as it is.

**Verified with Foundry.** The patched copy is [patch/src/test/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non.sol](patch/src/test/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non.sol). [test/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non_patch.sol](test/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non_patch.sol) runs the same `Exploit` against it.

```bash
cd 19564-strict-equality-causes-token-purchase-failure-sigmaprime-non_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_buy_reverts_and_payment_stays` (control, original code) | PASS: handler holds 10001, token 1 stays with the handler |
| `test_control_greater_or_equal_delivers_nft` (original `>=` control) | PASS: buyer receives token 1, 5000 to each receiver, 1 unit of dust left |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buy should revert`; handler PAY balance 0, royalties 0 |
| `test_patched_roundedPurchaseDeliversNft` (functionality) | PASS: 10001 delivers token 1, `totalPaid` 10000, 5000 recorded each; 10000 splits exactly and delivers token 2 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed handler. "Go to the fix" stops on `require(purchaseCost >= paid)`, which accepts the rounded 10000.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19564-strict-equality-causes-token-purchase-failure-sigmaprime-non.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/satori-sports/satori-sports-token-royalties/review.pdf
