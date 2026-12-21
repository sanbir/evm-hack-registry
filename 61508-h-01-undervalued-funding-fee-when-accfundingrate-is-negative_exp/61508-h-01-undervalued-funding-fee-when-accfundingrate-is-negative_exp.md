# Ostium — shorts keep 300000 USDC when the funding rate is negative

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/arithmetic/precision-loss

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative_exp.sol](test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative.md -->
<!-- date: 2025-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — longs are paid **100000 USDC** instead of **400000**, and the short keeps the **300000** difference |
| **Protocol** | Ostium funding |
| **Vulnerable code** | A negative `accFundingRate` is still scaled by `oiLong / oiShort` onto the short side |
| **Bug class** | Funding is undervalued when oiDelta is negative |
| **Finding** | Pashov Audit Group — Ostium, 21 January 2025 · id 61508 |
| **Report** | [Pashov Ostium review](https://github.com/pashov/audits/blob/master/team/md/Ostium-security-review_2025-01-21.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative.md) |
| **Status** | Reproduced as a local settle of one negative rate. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Open interest is **100** long and **400** short, so oiDelta is negative. `accFundingRate` is **-1000**. Shorts should pay the full rate. Longs should receive that rate scaled by `oiShort / oiLong`.

The settle always writes the full rate onto longs and the rate scaled by `oiLong / oiShort` onto shorts. Longs are credited **100000 USDC**. The fair credit is **400000 USDC**. The escrow was funded with the fair **400000**, so the unpaid **300000** is returned to the short.

The control sets `valueLong = rate * oiShort / oiLong` and pays longs **400000 USDC**. The short receives nothing back.

## The vulnerable code

```solidity
valueLong = accFundingRate;
// @> VULN: negative rate is still scaled only onto the short side
valueShort = accFundingRate * int256(oiLong) / int256(oiShort);
```

## Preconditions

- `oiLong = 100` and `oiShort = 400`.
- `accFundingRate = -1000`.
- The vault holds **400000 USDC**, which is the amount shorts should pay.

## Attack walkthrough

1. Settle the negative rate.
2. `valueLong` is **-1000**. `valueShort` is **-250**.
3. The long credit is `1000 * 100 = 100000 USDC`.
4. That **100000** is transferred to the long trader.
5. The remaining **300000 USDC** is transferred to the short.

Control: the long credit is `1000 * 400 = 400000 USDC`, and the short balance stays 0.

## Diagrams

```mermaid
flowchart TD
  A["oiLong 100 and oiShort 400, rate -1000"] --> B["Longs are assigned the full rate"]
  B --> C["Shorts are assigned rate times 100 over 400"]
  C --> D["Long credit is 100000 USDC"]
  D --> E["Fair credit is 400000 USDC"]
  E --> F["Short is refunded the unpaid 300000 USDC"]
```

## Impact

Longs who should receive **400000 USDC** of funding receive **100000 USDC**. The short keeps the other **300000 USDC**.

## Remediation

When `accFundingRate` is negative, add the full rate to the short accumulator and scale the long accumulator by `oiShort / oiLong`.

## Sources

- [AuditVault finding 61508](https://github.com/Auditware/AuditVault/blob/main/findings/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative.md)
- [Pashov Ostium review, 21 January 2025](https://github.com/pashov/audits/blob/master/team/md/Ostium-security-review_2025-01-21.md)

### Taxonomy

- `severity/high`
- `vuln/logic/fee-calculation` · `vuln/arithmetic/precision-loss`

## Fix

**Scale a negative funding rate onto longs and charge shorts in full.** When `accFundingRate` is
negative, `settle()` writes the full rate to the short side and scales the long side by
`oiShort / oiLong`. Storage layout and the external interface stay the same. This is the
accounting Ostium shipped in `OstiumPairInfos.getPendingAccFundingFees`
([public source](https://github.com/0xOstium/smart-contracts-public/blob/67d1971b26c9cfb9a1a0b5431d4d6a8af8984f36/src/OstiumPairInfos.sol#L637-L647)):
a negative rate is applied in full to shorts and scaled by `openInterestShort / openInterestLong`
onto longs.

```diff
         if (oiLong > 0) {
-            // @> VULN: negative rate is still applied in full to longs, then scaled onto shorts
-            valueLong = accFundingRate;
-            valueShort = accFundingRate * int256(oiLong) / int256(oiShort);
+            // FIX: negative rate is paid in full by shorts and scaled up for longs
+            valueLong = accFundingRate * int256(oiShort) / int256(oiLong);
+            valueShort = accFundingRate;
         }
```

**Why it stops the exploit.** The settle used to set `valueLong = -1000`, so the long credit was
`1000 * 100 = 100000` USDC and the short was refunded the other `300000` of the `400000` escrow.
With the scaled `valueLong = -4000`, the long credit is `400000` USDC and `shortRefund` is `0`.
The same `Exploit.run()` then reads `longGot = 400000` and reverts on
`require(longGot == LONG_PAID, "long credit")`. The revert rolls the settle back, so the vault
still holds `400000` USDC and the short keeps `0`.

**Provenance.** Pashov H-01 asked to account for the funding fee correctly when `oiDelta` is
negative, and the January 2025 report marks the finding Resolved (fixes-review commit
`ee3640b7` on `0xOstium/smart-contracts`, which is no longer public). The patch applies that
negative-rate branch to this PoC's `settle()`. The control contract `FundingFixed` already used
the same long-side scale.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative.sol](patch/src/test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative.sol);
[test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative_patch.sol](test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_longs_receive_100000_instead_of_400000` (control, original code) | PASS: longs receive 100000 USDC, the short keeps 300000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `long credit`; vault still holds 400000 USDC, short balance 0 |
| `test_patched_negativeRatePaysLongsInFull` (functionality) | PASS: settle pays the long trader 400000 USDC and refunds the short 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same settle against the fixed funding vault. "Go to the fix" stops on the long-credit line, which
now pays 400000 USDC.
