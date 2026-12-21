# FeeManager miscalculates performance fees — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/arithmetic/precision-loss
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.md -->
<!-- date: 2025-07 -->

**AuditVault finding:** `62110` · `H-5: Incorrect performance fee calculation in `FeeManager``

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — FeeManager miscalculates performance fees |
| **Protocol** | [[Mellow]] Flexible Vaults |
| **Finding** | AuditVault #62110 |
| **Report** | [https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses an issue found in the performance fee calculation of the Mellow Flexible Vaults protocol. The current formula used in the FeeManager.calculateFee function is incorrect and leads to incorrect fee calculations. The root cause of the issue is that the formula assumes that the price difference can be directly multiplied by the total shares, which is not the case. This can result in incorrect performance fee calculations. The report also includes a suggested correction to the formula to properly convert the price difference to share amounts. The protocol team has fixed this issue in their code.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Divide the performance fee by the current share price.** The reduction's fee line now
divides by `1e6 * price` instead of `1e24`. A public `calculateFee` helper is added so an
honest report can still be priced after `run()` starts reverting; `run()` keeps the same
signature. Storage layout is unchanged. This is the fix Mellow shipped
([flexible-vaults commit e181487](https://github.com/mellow-finance/flexible-vaults/commit/e181487a3db3358203beb219f5ffcc6744ba84ab)):
`FeeManager.calculateFee` uses `priceD18 * 1e6` as the `mulDiv` denominator.

```diff
-        buggyFee=(minPrice-price)*performanceFee*totalShares/1e24; correctFee=(minPrice-price)*performanceFee*totalShares/(1e6*price); harmed=buggyFee!=correctFee; emit Proof(buggyFee,correctFee); require(harmed,"fee formula"); }
+        buggyFee=(minPrice-price)*performanceFee*totalShares/(1e6*price); correctFee=(minPrice-price)*performanceFee*totalShares/(1e6*price); harmed=buggyFee!=correctFee; emit Proof(buggyFee,correctFee); require(harmed,"fee formula"); }
+
+    /// @dev FIX: divide by priceD18 * 1e6, matching FeeManager.calculateFee after mellow-finance/flexible-vaults#21.
+    function calculateFee(uint256 minPriceD18_, uint256 priceD18, uint256 totalShares, uint256 performanceFeeD6) public pure returns (uint256 shares) {
+        if (priceD18 < minPriceD18_ && minPriceD18_ != 0) {
+            shares = (minPriceD18_ - priceD18) * performanceFeeD6 * totalShares / (priceD18 * 1e6);
+        }
+    }
```

**Why it stops the exploit.** `run()` still uses minPrice `100e18`, price `90e18`,
`totalShares` 100 and `performanceFee` `1e5`. The old divisor `1e24` produced fee shares
`100`. Dividing by `1e6 * 90e18` produces `1`, the same value as `correctFee`.
`harmed = buggyFee != correctFee` is then false, so `require(harmed, "fee formula")`
reverts and the `Proof(buggy: 100, correct: 1)` write is rolled back. The same helper
returns `1` for those inputs, `33333333333333333` for the protocol unit-test inputs
(`1 ether`, `0.9 ether`, `1 ether`, `3e5`), and `0` when price is not below minPrice.

**Provenance.** Sherlock H-5 recommended
`Math.mulDiv(minPriceD18_ - priceD18, performanceFeeD6 * totalShares, 1e6 * priceD18)`.
Mellow shipped that denominator in
[PR #21](https://github.com/mellow-finance/flexible-vaults/pull/21) (commit e181487).
This reduction still had the audited `1e24` divisor; the patch replaces it with
`1e6 * price`, the same product. The extra public helper is the reduction's stand-in
for `FeeManager.calculateFee`; the real protocol already had that function.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.sol](patch/src/test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.sol);
[test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher_patch.sol](test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof(buggy: 100, correct: 1)` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fee formula`; patched fee for the same inputs is 1 |
| `test_patched_performanceFeeUsesCurrentPrice` (honest fee) | PASS: PoC inputs yield 1 share; protocol unit-test inputs yield 33333333333333333; price at minPrice yields 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed formula. "Go to the fix" stops on the fee line that now divides by
`1e6 * price`.

## How to reproduce

```bash
cd evm-hack-registry/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.md)
- [https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging)
- [Synthetic test](test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.sol)

*Reference: https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging*
