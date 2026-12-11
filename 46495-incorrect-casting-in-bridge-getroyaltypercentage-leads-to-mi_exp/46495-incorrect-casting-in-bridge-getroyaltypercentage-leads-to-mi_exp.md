# Sweep n Flip — probe royalty amount is used as the percentage

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/input-validation/wrong-type

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi.md -->
<!-- date: 2024-11 -->

## Key info

| | |
|---|---|
| **Protocol** | Sweep n Flip bridge |
| **Finding** | Cantina, November 2024, AuditVault 46495 |
| **Vulnerable code** | `_getRoyaltyPercentage` returns the `royaltyInfo` amount |
| **Harm** | On a 1 ether sale the creator receives 0.001 ether instead of 0.01 ether. The seller keeps the 0.009 ether. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`_getRoyaltyPercentage` calls `royaltyInfo(0, 1000)`. A 1% royalty returns 10, which is 1% of the probe price, and that 10 is used as basis points. The callback sale then pays `salePrice * 10 / 10000`.

For a 1 ether sale that is `1e15` (0.001 ether), the figure in the report. The fair percentage is `10 * 10000 / 1000 = 100` bps, and 1% of 1 ether is `1e16`. The creator is short `9e15`. The seller receives `1 ether - 1e15`.

## The vulnerable code

```solidity
function _getRoyaltyPercentage(RoyaltyNft nft) internal view returns (uint256) {
    (, uint256 royaltyAmount) = nft.royaltyInfo(0, PROBE);
    // @> VULN: the absolute royalty for the probe price is returned as the percentage.
    return royaltyAmount;
}
```

`PROBE` is 1000. The sale applies the returned value as basis points:

```solidity
royaltyPaid = salePrice * pct / BPS;
```

## Root cause

`royaltyInfo` returns an absolute amount for the sale price it was given. The bridge treats that amount as a percentage and applies it to a different, much larger sale. A small probe price makes a 1% royalty look like 10 bps.

## Preconditions

The NFT reports a 1% royalty. The bridge probes at price 1000. The settled sale is 1 ether. The buyer has approved that amount. No second block.

## Attack walkthrough

1. `royaltyInfo(0, 1000)` returns 10.
2. The bridge settles a 1 ether sale and uses 10 as the percentage.
3. The creator receives `1e18 * 10 / 10000 = 1e15`.
4. The seller receives `1e18 - 1e15`.
5. The fair royalty is `1e16`. The creator is short `9e15`.

## Diagrams

```mermaid
flowchart TD
    A["1 percent of probe price 1000 is 10"] --> B["Bridge returns 10 as the percentage"]
    B --> C["1 ether sale pays 10 basis points"]
    C --> D["Creator receives 0.001 ether"]
    D --> E["Fair 1 percent is 0.01 ether"]
    E --> F["Seller keeps the 0.009 ether gap"]
```

## Impact

The creator is paid 0.001 ether on a 1 ether sale. The royalty they set is 0.01 ether. The seller keeps the 0.009 ether difference.

## Remediation

Convert the probe result back into basis points: `royaltyAmount * 10000 / probePrice`. Apply that percentage to the real sale price.

## Fix

**Convert the probe royalty back into basis points before applying it.** `_getRoyaltyPercentage`
still probes `royaltyInfo(0, PROBE)`, but it now returns `royaltyAmount * 10_000 / PROBE`, the
royalty as basis points of the probe price, instead of the raw amount. Nothing else changes: same
probe price, same token ID 0, same storage and interface.

```diff
     function _getRoyaltyPercentage(RoyaltyNft nft) internal view returns (uint256) {
         (, uint256 royaltyAmount) = nft.royaltyInfo(0, PROBE);
-        // @> VULN: the absolute royalty for the probe price is returned as the percentage.
-        return royaltyAmount;
+        // FIX: convert the royalty for the probe price back into basis points (10_000 = 100%).
+        return royaltyAmount * 10_000 / PROBE;
     }
```

**Why it stops the exploit.** The underpayment comes from applying the probe amount (10) as if it
were basis points. With the fix, 10 becomes `10 * 10000 / 1000 = 100` bps, so `executeSale` pays
the creator `1 ether * 100 / 10000 = 1e16` (0.01 ether), the same figure `royaltyInfo` gives for a
1 ether sale, and the seller gets 0.99 ether instead of 0.999 ether. The PoC's run requires the
creator to have received only `1e15`, so it reverts with `callback paid 0.001 ether` and the sale
is rolled back.

**Provenance.** Cantina's recommendation (finding 3.2.1 of the
[report](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf)) is to make
`_getRoyaltyPercentage` return the real royalty percentage for the sale price it passes to
`royaltyInfo`. Sweep n' Flip fixed it in snf-bridge-contracts-v1 PR 12, which is not public; Cantina
verified the fix and noted that it still probes token ID 0, which can revert for collections whose
IDs start at 1. The patch implements the recommendation and keeps the probe as it is. The scale is
written as the literal `10_000` (equal to `BPS`) so the Playground can attribute the conversion to
its own line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi.sol](patch/src/test/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi.sol);
[test/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi_patch.sol](test/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_probe_amount_is_paid_as_a_percentage` (control, original code) | PASS: creator got 1e15, fair 1e16, seller kept 9e15 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `callback paid 0.001 ether`; the same 1 ether sale then pays the creator 1e16 and the seller 0.99 ether |
| `test_patched_royaltyMatchesSalePrice` (functionality) | PASS: sales of 1, 3 and 250 ether each pay the creator exactly `royaltyInfo` for the real price (2.54 ether in total) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed bridge. "Go to the fix" stops on the line that turns the probe amount
into 100 basis points.

## How to reproduce

```bash
cd 46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46495-incorrect-casting-in-bridge-getroyaltypercentage-leads-to-mi.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf
