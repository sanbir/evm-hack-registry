# uint256 amount truncates to uint160 — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/input-validation/wrong-type · vuln/arithmetic/underflow
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.md -->
<!-- date: 2024-11 -->

**AuditVault finding:** `44371` · `H-1: Unsafe Type Casting in Token Amount Handling`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — uint256 amount truncates to uint160 |
| **Protocol** | [[Oku'S New Order Types Contract Contest]] |
| **Finding** | AuditVault #44371 |
| **Report** | [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses an issue found in the rotocol's handling of token amounts. The contracts use unsafe type casting from uint256 to uint160, which can lead to silent overflow or underflow conditions. This can potentially allow users to create orders with mismatched amounts, leading to fund loss or manipulation of the system. The root cause of this issue is that Solidity 0.8.x does not protect against data loss during type casting. The contracts perform direct casting without validation in several critical functions. An example of this is the `StopLimit::modifyOrder()` function, which takes `uint256 amountIn` as input and casts it to uint160 inside the `handlePermit` function. This can result in the amount becoming very small and the user being able to drain the contract by modifying their order. The user must have enough tokens and be able to interact with the contract's order cre

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.sol.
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

**Require the amount to fit in uint160 before casting it for the Permit2 pull.** One line is
added before the cast: `require(requested < type(uint160).max, "uint160 overflow")`. Nothing
else changes: the storage layout, the interface and the cast itself are as before. This is the
check Oku shipped
([commit 17332a8](https://github.com/gfx-labs/oku-custom-order-types/commit/17332a8028c97b2da7f0c155b7b6db908a7510b9),
in the audit-fix PR [gfx-labs/oku-custom-order-types#1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)
that Sherlock lists for this issue), placed before every `uint160` Permit2 amount in `Bracket`,
`StopLimit` and `OracleLess`.

```diff
     function run() external { requested=uint256(type(uint160).max)+7;
         // @> permit2.transferFrom(owner, address(this), amount, token); where amount is uint160(amountIn)
+        require(requested < type(uint160).max, "uint160 overflow"); // FIX: refuse amounts that do not fit in uint160 (Oku commit 17332a8)
         pulled=uint160(requested); harmed=requested!=uint256(pulled); emit Proof(requested,pulled); require(harmed,"cast safe"); }
```

**Why it stops the exploit.** The attack books an order amount of `type(uint160).max + 7`
(about 1.46e48) while the `uint160` cast keeps only the low 160 bits, so Permit2 would pull 6
units. With the fix the amount is checked before the cast: the require fails with
`uint160 overflow`, the run is rolled back, and nothing is booked (`requested` 0, `pulled` 0,
`harmed` false). Amounts that fit are cast unchanged.

**Provenance.** The Sherlock report (issue #64) recommends OpenZeppelin's `SafeCast`; the
protocol's own fix is the inline require above, adopted verbatim. Its strict `<` also rejects
exactly `type(uint160).max` (about 1.46e48 units), an amount no real token balance reaches. The
PoC is a minimal model with no token or Permit2 contract and no honest entry point (`run()`
always uses the oversized amount), so the functionality test checks the same guard expression
with in-range amounts in a small harness.

**Verified with Foundry.** The patched copy of the PoC's contract is
[patch/src/test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.sol](patch/src/test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.sol);
[test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok_patch.sol](test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: requested 1461501637330902918203684832716283019655932542982, pulled 6 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `uint160 overflow`; `requested` 0, `pulled` 0, `harmed` false |
| `test_patched_inRangeAmountsPulledInFull` (functionality) | PASS: 0, 1, 1e24 and `type(uint160).max - 1` pass through unchanged; `type(uint160).max` and the PoC's amount revert |
| `test_patched_rejectedRunLeavesNoState` | PASS: repeated runs revert and leave no state |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops on the new require, where the oversized
amount is rejected before the cast.

## How to reproduce

```bash
cd evm-hack-registry/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.md)
- [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging)
- [Synthetic test](test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.sol)

*Reference: https://github.com/sherlock-audit/2024-11-oku-judging*
