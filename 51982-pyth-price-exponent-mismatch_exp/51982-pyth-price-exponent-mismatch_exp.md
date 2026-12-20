# Pyth price and exponent mismatch — AuditVault 51982

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51982.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/oracle/wrong-feed · vuln/logic/price-calculation

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 51982 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/51982-pyth-price-exponent-mismatch.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

A negative Pyth price is converted to an unsigned reported value while the signed stored value remains negative.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/51982-pyth-price-exponent-mismatch.sol](test/51982-pyth-price-exponent-mismatch.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Reject non-positive Pyth prices and scale the report by 10^expo.** `setPrice` now reverts when the signed price is not positive, then writes `reported` as the unsigned mantissa scaled by `10^expo` (divide when the exponent is negative, multiply when it is zero or positive). Storage layout and the `setPrice(int64,int32)` interface are unchanged. This is the adjustment Relative Finance shipped for `PythDataStreamProvider` ([Halborn RFX v2.1 finding 7.1](https://github.com/rfx-exchange/rfx-deployments/blob/main/audits/halborn-2.pdf), remediation commit `53b871efdaa63437c8397aa7bae4f3cdb6364ae5`): reject `minPrice`/`maxPrice` `<= 0`, then divide the data-stream multiplier by `10^|expo|` when `expo < 0` and multiply when `expo >= 0`.

```diff
     int64 public storedPrice; int32 public storedExpo; uint256 public reported;
-    function setPrice(int64 p, int32 e) external { storedPrice = p; storedExpo = e; reported = uint64(uint64(p)); }
+    function setPrice(int64 p, int32 e) external {
+        require(p > 0, "InvalidDataStreamPrices");
+        storedPrice = p;
+        storedExpo = e;
+        uint256 price = uint256(uint64(p));
+        if (e < 0) {
+            reported = price / (10 ** uint32(-e));
+        } else {
+            reported = price * (10 ** uint32(e));
+        }
+    }
```

**Why it stops the exploit.** The attack calls `setPrice(-5, -2)`. On the original code that wrote `reported = 18446744073709551611` (`2^64 - 5`) while `storedPrice` stayed `-5`, so `success` became true. After the patch the same call reverts with `InvalidDataStreamPrices`; `reported` stays 0 and `success` stays false. A later honest `setPrice(500, -2)` reports `5`.

**Provenance.** Halborn finding 7.1 recommended scaling by the signed exponent; Relative Finance shipped that scale together with the `price <= 0` revert (the same commit also closed finding 7.4). The GitHub repository and commit now return 404; the shipped snippet is in the [Halborn v2.1 PDF](https://github.com/rfx-exchange/rfx-deployments/blob/main/audits/halborn-2.pdf). This reduced model has no data-stream multiplier or `FLOAT_PRECISION`, so the signed-exponent scale is applied to `reported` itself. The write-up TL;DR describes the reduced model's negative-price wrap; the audit finding is that a price below 1 arrives as a positive mantissa with a negative exponent.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51982-pyth-price-exponent-mismatch.sol](patch/src/test/51982-pyth-price-exponent-mismatch.sol); [test/51982-pyth-price-exponent-mismatch_patch.sol](test/51982-pyth-price-exponent-mismatch_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `setPrice(-5, -2)` writes `reported = 18446744073709551611`, `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `InvalidDataStreamPrices`; `reported`, `storedPrice`, and `success` stay 0 / false |
| `test_patched_negativeExpoDividesReportedPrice` (functionality) | PASS: `setPrice(500, -2)` reports 5; expo 0 keeps 7; expo 2 turns 3 into 300 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `setPrice`. "Go to the fix" stops on the `setPrice(-5, -2)` call that now reverts.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/51982.md
- Original report: https://www.halborn.com/audits/rfx-exchange/v21
- Synthetic reduction: test/51982-pyth-price-exponent-mismatch.sol (local reduction)

*Reference: [AuditVault finding 51982](https://github.com/Auditware/AuditVault/blob/main/findings/51982.md)*
