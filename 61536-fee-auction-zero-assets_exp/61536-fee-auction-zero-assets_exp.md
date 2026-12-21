# CAP Labs — fee auction charges for zero assets

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61536-fee-auction-allows-buying-zero-assets-leading-to-front-runni.md -->
<!-- date: 2025-05 -->

> **Vulnerability classes:** vuln/defi/fee-manipulation · vuln/defi/sandwich-attack · vuln/input-validation/missing

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 61536-fee-auction-zero-assets invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | A losing buyer pays the auction price and receives no basket assets |
| Vulnerable contract | FeeAuction (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/61536-fee-auction-zero-assets.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2025-05 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/defi/fee-manipulation · vuln/defi/sandwich-attack · vuln/input-validation/missing |

## TL;DR

FeeAuction.buy does not bind a purchase to an auction or require a non-empty basket. A front-runner drains the basket, then the victim pays the doubled price for zero output.

## Background

AuditVault finding [61536-fee-auction-zero-assets](https://github.com/Auditware/AuditVault/blob/main/findings/61536-fee-auction-allows-buying-zero-assets-leading-to-front-runni.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/61536-fee-auction-zero-assets.sol](test/61536-fee-auction-zero-assets.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

_transferOutAssets only conditionally transfers positive balances and never rejects an all-zero output.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. The first buy drains 100 units; the second still records payment, advances price to 4, and returns zero.
2. The `run()` method requires the broken invariant and sets `confirmed`; the Forge trace records a passing test at [output.txt:355](output.txt).
3. The remediation is to validate the accounting/state transition before accepting the external call or to consume the one-time state.

## Diagrams

```mermaid
flowchart TD
    A["Attacker invokes public path"] --> B["Vulnerable state transition"]
    B --> C["Inconsistent accounting or revert"]
    C --> D["Reported protocol harm"]
```

## Remediation

Validate external addresses and returned balances before updating state, and make each one-time transition explicit. Add invariant tests covering zero/deflationary/epoch-boundary inputs.

## Fix

**Reject a fee-auction buy that would transfer zero assets.** `buy` now requires the
basket balance to be greater than zero before it charges `auctionPrice`. Storage layout
and the external interface are unchanged. Trail of Bits recommended this short-term
check for TOB-CAP-13: revert if the sum of asset balances is zero before accepting
payment.

```diff
     function buy() external returns (uint256[] memory balances) {
         balances = new uint256[](1);
         balances[0] = assetBalance;
-        // @> VULN: no auction identifier or non-zero-output check is supplied by the buyer.
+        require(balances[0] > 0, "zero assets"); // FIX: reject a purchase that would transfer nothing
         totalPaid += auctionPrice;
         if (balances[0] > 0) assetBalance = 0;
         auctionPrice *= 2;
     }
```

**Why it stops the exploit.** The first `buy` still takes the 100-unit basket, sets
`totalPaid` to 1, and doubles `auctionPrice` to 2. The second `buy` then reads
`assetBalance` 0, so `require(balances[0] > 0)` reverts with `zero assets` before any
payment is recorded. `run()` rolls back: the auction is left as the constructor created
it (100 assets, price 1, `totalPaid` 0) and `confirmed` stays false. An honest first
buyer still receives 100; a later buy against the emptied basket reverts and does not
charge again.

**Provenance.** The Trail of Bits report's short-term recommendation for this finding
is the zero-output check above
([security review PDF](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)).
CAP Labs resolved TOB-CAP-13 in
[PR #92](https://github.com/cap-labs-dev/cap-contracts/pull/92) by adding a
buyer-supplied `_maxPrice` (and `_minAmounts` for the related empty-array finding).
This reduced `buy()` takes no arguments, so those parameters cannot be added without
changing the selector the exploit calls. In this sequential PoC the second `buy()`
also observes the already-doubled price, so a `maxPrice` equal to the current price
would still succeed. The patch therefore applies the report's zero-output check to
the reduced basket.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61536-fee-auction-zero-assets.sol](patch/src/test/61536-fee-auction-zero-assets.sol);
[test/61536-fee-auction-zero-assets_patch.sol](test/61536-fee-auction-zero-assets_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: second buy is charged, basket stays empty, `totalPaid` is 3, price is 4 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `zero assets`; auction still holds 100, `totalPaid` 0, price 1 |
| `test_patched_honestBuyStillPaysOutBasket` (functionality) | PASS: first buy returns 100 and charges 1; a second empty buy reverts and leaves `totalPaid` 1 and price 2 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed auction. "Go to the fix" stops on the second `buy()` call,
which now reverts because the basket is empty.

## How to reproduce

```bash
cd 61536-fee-auction-zero-assets_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/61536-fee-auction-zero-assets.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61536-fee-auction-allows-buying-zero-assets-leading-to-front-runni.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)
- Reduced local source: [test/61536-fee-auction-zero-assets.sol](test/61536-fee-auction-zero-assets.sol)
- Forge regression: [test/61536-fee-auction-zero-assets_exp.sol](test/61536-fee-auction-zero-assets_exp.sol)

