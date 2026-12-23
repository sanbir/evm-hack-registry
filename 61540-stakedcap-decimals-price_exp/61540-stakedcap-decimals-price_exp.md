# CAP Labs — decimal count creates an inaccurate staked price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.md -->
<!-- date: 2025-05 -->

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/arithmetic/precision-loss · vuln/logic/price-calculation

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 61540-stakedcap-decimals-price invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | Price is mis-scaled by orders of magnitude, enabling incorrect collateral valuation |
| Vulnerable contract | StakedCapAdapter (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/61540-stakedcap-decimals-price.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2025-05 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/arithmetic/decimal-mismatch · vuln/arithmetic/precision-loss · vuln/logic/price-calculation |

## TL;DR

The adapter multiplies by capTokenDecimals and divides by stakedTokenDecimals instead of applying 10**decimals. Six- and eighteen-decimal assets therefore receive a nonsensical price.

## Background

AuditVault finding [61540-stakedcap-decimals-price](https://github.com/Auditware/AuditVault/blob/main/findings/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/61540-stakedcap-decimals-price.sol](test/61540-stakedcap-decimals-price.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

A decimal count is treated as a scaling factor, collapsing 10^6/10^18 normalization into 6/18.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. For raw=2 ether, 6/18 decimals produce 666666666666666666 instead of the normalized 2,000,000.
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

**Scale the staked price by ten to the power of the decimal counts.** `price()` now multiplies by `10 ** capTokenDecimals` and divides by `10 ** stakedTokenDecimals`. Storage layout and the external interface stay the same; `correctedPrice` is unchanged. This is the fix CAP Labs shipped ([PR #105](https://github.com/cap-labs-dev/cap-contracts/pull/105), commit [c5e4518](https://github.com/cap-labs-dev/cap-contracts/commit/c5e4518293362a6dc15002480c36418d0d39aee8)): `StakedCapAdapter.price` sets `capTokenDecimals = 10 ** IERC20Metadata(capToken).decimals()`.

```diff
-        // @> VULN: decimal counts are used instead of 10 ** decimal scaling factors.
-        return rawPrice * capTokenDecimals / stakedTokenDecimals;
+        // FIX: scale by 10 ** decimals, as CAP Labs did in PR #105.
+        return rawPrice * (10 ** capTokenDecimals) / (10 ** stakedTokenDecimals);
```

**Why it stops the exploit.** The run asks `price(2e18, 6, 18)`. The original code returns `2e18 * 6 / 18 = 666666666666666666`. The patched code returns `2e18 * 10**6 / 10**18 = 2e6`, matching `correctedPrice`. `run()` then requires the two prices to differ, so it reverts with `decimal mismatch not reproduced` and `confirmed` stays false. Honest quotes still work: 18/18 and 6/6 leave the raw `2e18`, and a 6-decimal raw `2e6` quoted at 18 decimals returns `2e18`.

**Provenance.** Trail of Bits (TOB-CAP-17) recommended using the proper scaling factors instead of the decimal counts. CAP Labs shipped that in PR #105. The reduced model has no ERC-4626 vault; it takes the two decimal counts as arguments and already records the intended formula in `correctedPrice`. The patch applies `10 **` to both counts in `price()`, matching that formula. The write-up's Remediation section is generic and does not describe this decimal change.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61540-stakedcap-decimals-price.sol](patch/src/test/61540-stakedcap-decimals-price.sol); [test/61540-stakedcap-decimals-price_patch.sol](test/61540-stakedcap-decimals-price_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: `price(2e18, 6, 18)` returns `666666666666666666`; `correctedPrice` returns `2e6`; `confirmed` is true |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `decimal mismatch not reproduced`; `confirmed` stays false; `price(2e18, 6, 18)` returns `2e6` |
| `test_patched_priceNormalizesHonestQuotes` (functionality) | PASS: 18/18 and 6/6 leave `2e18`; 6/18 of `2e18` is `2e6`; 18/6 of `2e6` is `2e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed adapter. The fix is line 11 of the same source file (`StakedCapAdapter.price`). `Exploit` creates the adapter, and the Playground has no separate source view for it, so "Go to the fix" stops on the `adapter.price(2e18, 6, 18)` call in `run()` (line 34), which runs line 11 and now returns `2e6`.

## How to reproduce

```bash
cd 61540-stakedcap-decimals-price_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/61540-stakedcap-decimals-price.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)
- Reduced local source: [test/61540-stakedcap-decimals-price.sol](test/61540-stakedcap-decimals-price.sol)
- Forge regression: [test/61540-stakedcap-decimals-price_exp.sol](test/61540-stakedcap-decimals-price_exp.sol)
