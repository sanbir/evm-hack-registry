# Liquidator can increase a position while liquidating — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/input-validation/missing
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.md -->
<!-- date: 2023-10 -->

**AuditVault finding:** `28948` · `H-1: Liquidator can liquidate user while increasing user position to any value, stealing all Market funds or bricking the contract`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Liquidator can increase a position while liquidating |
| **Protocol** | [[Perennial]] |
| **Finding** | AuditVault #28948 |
| **Report** | [https://github.com/sherlock-audit/2023-10-perennial-judging](https://github.com/sherlock-audit/2023-10-perennial-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report is about a vulnerability found in the Market contract of the Perennial Protocol. The vulnerability allows a malicious liquidator to liquidate a user while increasing their position to any value, including the maximum possible value of 2^62-1, which would result in all users losing all funds deposited into the Market. The vulnerability is caused by the fact that the `closable` value is calculated as the maximum possible position size that can be closed even if some pending position updates are invalidated due to an invalid oracle version. This means that it is possible for the user to have `closable = 0` while having the new (current) position size of any amount, which makes it possible for the malicious liquidator to liquidate the user while increasing their position size to any value. Proof of concept code was provided to demonstrate the scenario, and a recommendation of

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.sol.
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

**Reject a protected order that does not decrease the position.** A protected update reverts with `MarketInvalidProtectionError` when `newPosition >= position`. `closable == 0` stays a requirement for applying the new size, and the settled size is still written only after that check. Storage layout is unchanged, and `run()` still takes no arguments and still requests `1_000_000`. `liquidate(uint256)` passes an order size the way `Market.update` already does, so a decreasing liquidation can still settle. This is the check Perennial shipped ([pull request 149](https://github.com/equilibria-xyz/perennial-v2/pull/149)).

```diff
 contract Exploit { uint256 public closable; uint256 public position; bool public liquidated; bool public harmed; event Proof(uint256 position);
-    function run() external { closable=0; position=1;
+    error MarketInvalidProtectionError();
+    function run() external { _protected(1_000_000); require(harmed,"increase blocked"); }
+    function liquidate(uint256 newPosition) external { _protected(newPosition); }
+    function _protected(uint256 newPosition) internal { closable=0; position=1;
         // @> !context.closable.isZero() || (other checks) lets a protected order increase a position
-        uint256 newPosition=1_000_000; if(closable==0) position=newPosition; liquidated=true; harmed=liquidated&&position>1; emit Proof(position); require(harmed,"increase blocked"); }
+        // Protected order must decrease: maker + long + short < 0 (perennial-v2 PR 149).
+        if (newPosition >= position) revert MarketInvalidProtectionError();
+        if(closable==0) position=newPosition; liquidated=true; harmed=liquidated&&position>1; emit Proof(position); }
 }
```

**Why it stops the exploit.** `run()` calls the protected update with `1_000_000` after setting the settled position to `1` and `closable` to `0`. `1_000_000 >= 1`, so the call reverts with `MarketInvalidProtectionError` before the new size is stored. After the revert, `position` is `0`, `liquidated` is false, and `harmed` is false. `liquidate(0)` still closes that settled size: `position` is `0`, `liquidated` is true, `harmed` is false, and `Proof` carries `0`. `liquidate(1)` and `liquidate(1_000_000)` revert with the same error.

**Provenance.** [Sherlock issue 5](https://github.com/sherlock-audit/2023-10-perennial-judging/issues/5) recommended adding `newOrder.maker.add(newOrder.long).add(newOrder.short).gte(Fixed6Lib.ZERO)` to the protected branch of `_invariant`. Equilibria shipped that check in [perennial-v2 pull request 149](https://github.com/equilibria-xyz/perennial-v2/pull/149) (commit `49f128b`), reverting with `MarketInvalidProtectionError`. This reduction has one absolute position, so the same predicate is `newPosition >= position`. That commit also made `beneficiary` and `coordinator` private; this patch keeps the protection check. The existing Remediation section is the generic synthetic template; the check above is the one that matches the finding.

**Verified with Foundry.** The patched contract is [patch/src/test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.sol](patch/src/test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.sol). [test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi_patch.sol](test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi_patch.sol) runs the same `Exploit.run()` against it. The original [test](test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi_exp.sol) is the control.

```bash
cd 28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof` position `1000000` (gas 327416) |
| `test_patched_exploitBlocked` (same `run()`, patched code) | PASS: reverts with `MarketInvalidProtectionError`; `position` `0`, `liquidated` false |
| `test_patched_decreasingLiquidationCloses` (functionality) | PASS: `liquidate(0)` settles `position` `0`, `liquidated` true, `harmed` false, `Proof` `0`; `liquidate(1)` and `liquidate(1_000_000)` revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the check that reverts when the new position is greater than or equal to the settled position.

## How to reproduce

```bash
cd evm-hack-registry/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.md)
- [https://github.com/sherlock-audit/2023-10-perennial-judging](https://github.com/sherlock-audit/2023-10-perennial-judging)
- [Synthetic test](test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.sol)

*Reference: https://github.com/sherlock-audit/2023-10-perennial-judging*
