# Order fill/modify reentrancy steals collateral — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/reentrancy/cross-function · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.md -->
<!-- date: 2024-11 -->

**AuditVault finding:** `44373` · `H-3: Lack of nonReentrant modifier in fillOrder() and modifyOrder() allows attacker to steal funds`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Order fill/modify reentrancy steals collateral |
| **Protocol** | [[Oku'S New Order Types Contract Contest]] |
| **Finding** | AuditVault #44373 |
| **Report** | [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report highlights an issue with the lack of a certain modifier in the code, which can allow an attacker to steal funds from the victim. The report explains the root causes and provides a detailed attack path, along with a proof of concept. The impact of this bug is considered to be high, as it can result in the loss of funds for both the victim and the protocol. The report also suggests adding the missing modifier to prevent this type of attack. The issue has been fixed by the protocol team in a recent update.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.sol.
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

**Add a nonReentrant guard to fill() and modify().** `OrderBook` gets a reentrancy lock (one
`bool` appended after `orderAmount` and `stolen`), a `nonReentrant` modifier that reverts with
`ReentrancyGuardReentrantCall()` when the lock is held, and that modifier on `fill()` and
`modify()`. The function bodies, the storage order and the external interface are unchanged.
This is the fix Oku shipped for `OracleLess.fillOrder()` and `modifyOrder()`
([commit e713905](https://github.com/gfx-labs/oku-custom-order-types/commit/e713905), in
[PR #1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)).

```diff
-contract OrderBook { uint256 public orderAmount=100; uint256 public stolen; function fill(address target) external { (bool ok,)=target.call(abi.encodeWithSignature("attack()")); require(ok,"target"); orderAmount=0; } function modify() external { stolen+=orderAmount; orderAmount=0; } }
+contract OrderBook { uint256 public orderAmount=100; uint256 public stolen; bool private locked; error ReentrancyGuardReentrantCall(); modifier nonReentrant() { if (locked) revert ReentrancyGuardReentrantCall(); locked=true; _; locked=false; } function fill(address target) external nonReentrant { (bool ok,)=target.call(abi.encodeWithSignature("attack()")); require(ok,"target"); orderAmount=0; } function modify() external nonReentrant { stolen+=orderAmount; orderAmount=0; } }
```

**Why it stops the exploit.** The attack needs `modify()` to run inside `fill()`: the fill
target's `attack()` callback calls `modify()` while the order still holds 100, and `modify()`
credits it to `stolen`. With the fix, `fill()` holds the lock during the callback, so that
`modify()` reverts with `ReentrancyGuardReentrantCall()`. `attack()` fails, `fill()` reverts with
`target`, and `Exploit.run()` reverts with it: `stolen` stays 0 and the order keeps its 100.
Calls outside a fill are unaffected.

**Provenance.** The Sherlock finding ([issue #421](https://github.com/sherlock-audit/2024-11-oku-judging/issues/421))
recommends `nonReentrant` on `fillOrder()` and `modifyOrder()`. Oku's commit e713905 adds
OpenZeppelin's `nonReentrant` to `createOrder()`, `modifyOrder()` and `fillOrder()`; `OracleLess`
already inherited `ReentrancyGuard`. The synthetic `OrderBook` has no guard to inherit, so the
patch adds a minimal lock with the same error and puts it on the two functions the model has
(it has no `createOrder()`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.sol](patch/src/test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.sol);
[test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord_patch.sol](test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the re-entrant `modify()` credits 100 to `stolen` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `target`; on the same book and callback `stolen` is 0 and `orderAmount` stays 100; a callback that catches the error sees `ReentrancyGuardReentrantCall()` |
| `test_patched_fillAndModifyStillWork` (functionality) | PASS: an honest fill completes (order 0, nothing credited), `modify()` outside a fill credits 100, and the lock is released after each call |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `OrderBook`. "Go to the fix" stops on the `book.fill(target)` call
in `run()`, which now reverts because the callback's `modify()` is rejected.

## How to reproduce

```bash
cd evm-hack-registry/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.md)
- [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging)
- [Synthetic test](test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.sol)

*Reference: https://github.com/sherlock-audit/2024-11-oku-judging*
