# Hyperhyper — option premium is priced on the short input period

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/fee-calculation · vuln/logic/incorrect-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57738-h-01-option-premium-calculation-underprices-options-pashov-a_exp.sol](test/57738-h-01-option-premium-calculation-underprices-options-pashov-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57738-h-01-option-premium-calculation-underprices-options-pashov-a.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the buyer pays **7** ether and the seller is short **999976851851851851** wei |
| **Protocol** | Hyperhyper `Strategy._calculatePremium` |
| **Vulnerable code** | `optionPrices(period, ...)` instead of the rounded maturity |
| **Bug class** | Premium uses a shorter time than the option actually lives |
| **Finding** | Pashov Audit Group — Hyperhyper, 30 March 2025 · H-01 · id 57738 |
| **Report** | [Hyperhyper-security-review_2025-03-30.md](https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57738-h-01-option-premium-calculation-underprices-options-pashov-a.md) |
| **Status** | Reproduced with the audited maturity rounding and a linear time value |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`_computeMaturityDate` rounds expiry up to the last second of the day, so a 7-day input lasts longer than **604800** seconds. `_calculatePremium` still calls `optionPrices` with the input period.

On the replay timestamp the charged premium is **7 ether** (`365 ether * 7 days / 365 days`). The fair premium, using the rounded maturity, is **7999976851851851851** wei. The seller who hedges at the fair value is short **999976851851851851** wei.

Pricing `optionPrices` with `maturity - block.timestamp` makes charged equal fair. The short is **0**.

## The vulnerable code

```solidity
function _computeMaturityDate(uint256 period) public view returns (uint256 maturityTimestamp) {
    maturityTimestamp = block.timestamp + period;
    maturityTimestamp -= (maturityTimestamp % 1 days);
    maturityTimestamp += 1 days - 1;
}

premium = bs.optionPrices(period, notional);
```

The time value in this reduction is `notional * time / 365 days`, so the only difference between the two quotes is the time argument. The report's Black-Scholes numbers show the same direction: a 7-day call quoted at `8963759233891000000` against a maturity quote of `11675104193168500000`.

## Root cause

The option's lifetime and the time passed into the pricer are different values. Maturity is stored rounded up. The premium is not.

## Preconditions

- `period` is **7 days**.
- `block.timestamp + period` is not already the last second of a day, so the round-up adds time. It does on this block.

## Attack walkthrough

1. Read `actualDuration(7 days)`. It is greater than **604800**.
2. `buy` charges `optionPrices(period)` which is **7 ether**, and pulls that from the buyer.
3. The seller pays the buyer the fair hedge, `optionPrices(actualDuration)`.
4. The buyer's balance rises by the gap. The seller's reserve falls by the same gap.

Control: `StrategyFixed.buy` passes `actualDuration(period)` into `optionPrices`. Charged equals fair. Both balances are unchanged apart from the round trip. The short is **0**.

## Diagrams

```mermaid
flowchart TD
  A["Input period is 7 days"] --> B["Maturity is rounded up to the end of the day"]
  B --> C["optionPrices is called with the input period"]
  C --> D["Buyer pays 7 ether"]
  D --> E["Seller hedges the longer maturity and is short the gap"]
```

## Impact

The buyer pays less than the time they receive. Here that discount is **999976851851851851** wei on a **7 ether** quote, and the seller is short exactly that amount. The fixed quote charges the fair premium and the short is **0**.

## Remediation

Pass `maturity - block.timestamp` into `optionPrices`, not the raw `period` argument.

## Fix

**Price the premium on the time to the rounded maturity, not the input period.** The one line in
`_calculatePremium` that calls `optionPrices` now passes `_computeMaturityDate(period) - block.timestamp`
instead of `period`. Nothing else changes: `_computeMaturityDate` still rounds expiry up to the end
of the day, and the storage layout and interface are as before.

```diff
     function _calculatePremium(uint256 notional, uint256 period) public view returns (uint256 premium) {
-        // @> VULN: optionPrices is fed the input period, not maturity - block.timestamp.
-        premium = bs.optionPrices(period, notional);
+        // FIX: price the time the option actually lives: the rounded-up maturity minus now.
+        premium = bs.optionPrices(_computeMaturityDate(period) - block.timestamp, notional);
     }
```

**Why it stops the exploit.** The buyer's gain is the gap between the 7-day quote it is charged
(**7 ether**) and the fair premium for the rounded maturity that the seller hedges at. With the fix
the charge is that fair premium: **691198** seconds on this block, **7999976851851851851** wei on
365 ether notional. Charge and hedge cancel, so the seller is short **0**. The run's check that it
was charged the 7-day premium reverts with `charged is the 7-day premium`, the whole run is rolled
back, and buyer and seller each keep their 1000 PREM.

**Provenance.** Pashov Audit Group's recommendation for H-01: use the actual duration until the
maturity date in the premium calculation. The report lists a fixes-review commit in the
Hyperhyper repository, but that repository is not public and the report gives no per-finding fix
note, so the change the protocol shipped could not be checked. The patch applies the
recommendation where the premium is priced; the input period is still used to compute the
maturity.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57738-h-01-option-premium-calculation-underprices-options-pashov-a.sol](patch/src/test/57738-h-01-option-premium-calculation-underprices-options-pashov-a.sol);
[test/57738-h-01-option-premium-calculation-underprices-options-pashov-a_patch.sol](test/57738-h-01-option-premium-calculation-underprices-options-pashov-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_buyer_pays_the_short_period_and_the_seller_is_short` (control, original code) | PASS: charged 7 ether, fair 7999976851851851851 wei, seller short 999976851851851851 wei |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `charged is the 7-day premium`; buyer and seller keep 1000 PREM each; the 7-day quote is 7999976851851851851 wei for 691198 seconds |
| `test_patched_buyChargesFairPremium` (functionality) | PASS: an honest 7-day buy is charged the fair premium, both balances unchanged; quotes for 1, 7, 30 and 90 days match the PoC's `StrategyFixed` |
| `test_patched_noRoundingChargesPeriodQuote` (functionality) | PASS: when now + 7 days is already 23:59:59, the quote is exactly 7 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Strategy. "Go to the fix" stops on the `optionPrices` call that now
prices the time to maturity.

## Sources

- [AuditVault finding 57738](https://github.com/Auditware/AuditVault/blob/main/findings/57738-h-01-option-premium-calculation-underprices-options-pashov-a.md)
- [Pashov Hyperhyper review, 30 March 2025](https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md)
- [Hyperhyperfi/protocol@212acfd](https://github.com/Hyperhyperfi/protocol/blob/212acfdcd4066334ff5ea06ce46b0bbca7ca212f/src/core/pool/facets/LiquidityFacet.sol)

### Taxonomy

- `severity/high`
- `vuln/logic/price-calculation` · `vuln/logic/fee-calculation` · `vuln/logic/incorrect-calculation`
