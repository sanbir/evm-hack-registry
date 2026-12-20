# Bridge pays 99,000,000 units instead of 990,000

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/fee-calculation
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 98,010,000 extra destination base units are minted. Buggy payout 99,000,000, control 990,000 |
| **Vulnerable contract** | `Adapter.bridge` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Fee and payout use the raw integer and never scale 8 decimals down to 6 |

## TL;DR

The Solana adapter computes

`fee = amount * feePercent / 1000` and `amountWithoutFee = amount - fee`.

The amount is one token at 8 decimals, `100000000`. `feePercent` is 10, so the fee is 1%. The buggy path treats that integer as the destination amount and mints 99,000,000 units of a 6-decimal token. Scaling 8 decimals to 6 before the fee mints 990,000 units, which is 0.99 tokens. The bridge mints 98,010,000 units too many.

## Background

Halborn's RuneMine bridge reassessment says the Solana adapter's `Bridge` function does not account for token decimals, so fees and transfer amounts are wrong when the two sides use different decimals. The quoted lines are `adapter.go` 115. This reduction keeps that formula and the 8-versus-6 decimal gap the report describes.

## The vulnerable code

```solidity
function bridge(address to, uint256 amount) external returns (uint256 fee, uint256 amountWithoutFee) {
    // @> VULN: fee = rawAmount * feePercent / 1000; decimals are not in the formula
    fee = amount * FEE_PERCENT / 1000;
    amountWithoutFee = amount - fee;
    dest.mint(to, amountWithoutFee);
}
```

`FEE_PERCENT` is 10. The fixed path divides the amount by `10 ** (8 - 6)` before the same fee.

## Root cause

A percentage of the raw integer is only a percentage of the token when both sides share a decimal scale. Here the source integer is 10^8 per token and the destination token is 10^6 per token. Skipping that divide-by-100 mints about 100 times too much, minus the 1% fee on the unscaled amount.

## Preconditions

- Source decimals are 8. Destination decimals are 6. Amount is 100,000,000 (1 source token).
- Fee is 10 per 1,000, the 1% in the quoted `/ 1_000` formula.
- The control adapter is called with the same amount.

## Attack walkthrough

1. The buggy bridge mints 99000000 destination units ([output.txt:9](output.txt)).
2. The control bridge mints 990000 ([output.txt:11](output.txt)).
3. The excess is 98010000 ([output.txt:13](output.txt)).
4. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Amt["100000000 is 1 token at 8 decimals"] --> Raw["Fee is 1 percent of the raw integer"]
    Raw --> Mint["Destination is credited 99000000 units"]
    Mint --> Scale["Control divides by 100 first"]
    Scale --> Fair["Control credits 990000 units"]
```

## Impact

The destination user receives 99,000,000 base units of a 6-decimal token instead of 990,000. That is 99 tokens instead of 0.99. The extra 98,010,000 units are minted with no matching source tokens.

## Remediation

Convert the amount into destination base units before the fee. For an 8-decimal source and a 6-decimal destination, divide by 100, then apply `feePercent / 1000`.

```diff
-    fee = amount * FEE_PERCENT / 1000;
-    amountWithoutFee = amount - fee;
+    uint256 normalized = amount / (10 ** (SRC_DECIMALS - DST_DECIMALS));
+    fee = normalized * FEE_PERCENT / 1000;
+    amountWithoutFee = normalized - fee;
```

## Fix

**Scale the source amount to destination decimals before the fee.** `Adapter.bridge` now divides
the 8-decimal amount by `10 ** (SRC_DECIMALS - DST_DECIMALS)` and then applies the same
`feePercent / 1000` formula. Storage layout and the external interface are unchanged.
`FixedAdapter` is left as the original control path.

```diff
     function bridge(address to, uint256 amount) external returns (uint256 fee, uint256 amountWithoutFee) {
-        // @> VULN: fee = rawAmount * feePercent / 1000; decimals are not in the formula
-        fee = amount * FEE_PERCENT / 1000;
-        amountWithoutFee = amount - fee;
+        // FIX: scale the 8-decimal source amount down to 6-decimal destination units first
+        uint256 scale = 10 ** (SRC_DECIMALS - DST_DECIMALS);
+        uint256 normalized = amount / scale;
+        fee = normalized * FEE_PERCENT / 1000;
+        amountWithoutFee = normalized - fee;
         dest.mint(to, amountWithoutFee);
     }
```

**Why it stops the exploit.** The run bridges `100000000` (one token at 8 decimals) and then
requires `buggyFee == 1_000_000` and a destination credit of `99000000`. After the scale, the
normalized amount is `1000000`, the fee is `10000`, and `amountWithoutFee` is `990000`. The
`require(..., "fee")` reverts, the mint is rolled back, the destination user holds 0, and the
excess probe is never minted. Calling the patched adapter afterwards with the same amount
credits `990000`.

**Provenance.** Halborn finding 7.3 recommends modifying the amount calculation to account for
decimal places
([Off-chain Bridge Full Re-Assessment](https://www.halborn.com/audits/RuneMine/off-chain-bridge-full-re-assessment)).
The report marks the finding SOLVED because RuneMine issued destination tokens whose decimals
match the runes; it cites no `adapter.go` commit and no remediation hash. This patch applies
the recommendation to the PoC adapter, using the same scale-then-fee path already present in
`FixedAdapter`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine.sol](patch/src/test/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine.sol);
[test/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine_patch.sol](test/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_raw_amount_ignores_destination_decimals` (control, original code) | PASS: buggy payout 99000000, control 990000, excess 98010000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fee`; user balance 0, sink 0; patched `bridge` then pays fee 10000 and 990000 |
| `test_patched_bridgePaysScaledDestinationUnits` (functionality) | PASS: 1 source token pays 990000; 2 source tokens pay 1980000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed adapter. "Go to the fix" stops on the fee line that now uses the
scaled amount.

## How to reproduce

```bash
cd 51761-decimals-not-ignored-in-amount-calculation-halborn-runemine_exp
forge test -vv
```

## Sources

- AuditVault finding: [51761-decimals-not-ignored-in-amount-calculation-halborn-runemine](https://github.com/Auditware/AuditVault/blob/main/findings/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine.md)
- Halborn, RuneMine off-chain bridge: https://www.halborn.com/audits/RuneMine/off-chain-bridge-full-re-assessment
- Quoted `fee` and `amountWithoutFee` lines from `sol/adapter.go`
