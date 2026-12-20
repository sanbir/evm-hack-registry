# Reduced plugin price leaves excess payment trapped — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/input-validation/missing
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.md -->
<!-- date: 2025-01 -->

**AuditVault finding:** `53453` · `[H-01] Excess Payment When Plugin Owner Reduces Price`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Reduced plugin price leaves excess payment trapped |
| **Protocol** | Bullasv2 |
| **Finding** | AuditVault #53453 |
| **Report** | [https://github.com/shieldify-security/audits-portfolio-md/blob/main/BullasV2-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/BullasV2-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The report discusses a bug in the `Multicall` contract where the `click()` function does not properly check the `msg.value` sent by users. This can lead to a vulnerability where users may send more ETH than necessary, which gets locked in the contract. The bug is located in the `Multicall.sol` file and can be exploited if the plugin owner changes the `entryFee` while a user's transaction is pending. The team has fixed the issue and recommends checking the relationship between `msg.value` and `price` to prevent this bug from occurring.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.sol.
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

**Require click payment to equal the current plugin price.** `click` now reverts
`Multicall__InvalidPayment` unless the supplied amount equals `getPrice() * amount`.
Storage layout and the external interface stay the same. This is the fix Bullas
shipped ([fixes-review commit 806a269](https://github.com/Heesho/bull-ish/commit/806a26913363d020c99636f7d87c1155efad2531)):
`if (msg.value != price) revert Multicall__InvalidPayment();`. In this reduction
`supplied` stands in for `msg.value`.

```diff
-contract Multicall { Plugin public plugin; uint256 public retained; constructor(){plugin=new Plugin();} function click(uint256 amount,uint256 supplied) external { uint256 price=plugin.getPrice()*amount;
-        // @> no validation that msg.value == price
+contract Multicall { Plugin public plugin; uint256 public retained; error Multicall__InvalidPayment(); constructor(){plugin=new Plugin();} function click(uint256 amount,uint256 supplied) external { uint256 price=plugin.getPrice()*amount;
+        if (supplied != price) revert Multicall__InvalidPayment();
         retained=supplied-price; } }
```

**Why it stops the exploit.** `run()` still calls `click(1, 100)`. Price is 1, so
supplied 100 is not equal to price. The new check reverts `Multicall__InvalidPayment`
before `retained` is written. On the original code that call stored `retained = 99`.
After the patch, `retained` stays 0, `excess` stays 0, and `run()` reverts.

**Provenance.** Shieldify recommended checking `msg.value` against `price`, refunding
any excess, and reverting when payment is short
([finding H-01](https://github.com/shieldify-security/audits-portfolio-md/blob/main/BullasV2-Security-Review.md)).
The team instead required exact equality and reverted `Multicall__InvalidPayment`.
The patch follows that shipped check. The refund path is not used.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.sol](patch/src/test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.sol);
[test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif_patch.sol](test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `click(1, 100)` stores `retained = 99` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `Multicall__InvalidPayment`; `excess` stays 0 |
| `test_patched_exactPaymentStillClicks` (honest click) | PASS: `click(1, 1)` and `click(3, 3)` succeed with `retained = 0`; overpay and underpay revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to
replay the same attack against the fixed code. "Go to the fix" stops on `run()` after
`click(1, 100)` reverts.

## How to reproduce

```bash
cd evm-hack-registry/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.md)
- [https://github.com/shieldify-security/audits-portfolio-md/blob/main/BullasV2-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/BullasV2-Security-Review.md)
- [Synthetic test](test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/BullasV2-Security-Review.md*
