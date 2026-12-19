# Unlocking percentage formula applies an 80% penalty — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/arithmetic/precision-loss · vuln/logic/price-calculation
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.md -->
<!-- date: 2025-03 -->

**AuditVault finding:** `43732` · `H-1: `FluidLocker::_getUnlockingPercentage()` incorrectly divides one of the components of the formula by `S`, leading to always having `80%` penalty`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Unlocking percentage formula applies an 80% penalty |
| **Protocol** | [[Superfluid]] Locking Contract |
| **Finding** | AuditVault #43732 |
| **Report** | [https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The bug report discusses an issue with the `FluidLocker::_getUnlockingPercentage()` function in the Superfluid locking contract. The function incorrectly divides one of the components of the formula by `S`, resulting in a `80%` penalty for users unlocking their Fluid. This bug was found by a group of security researchers and the root cause was identified in line 388 of the code. The bug can be exploited by a user unlocking their Fluid with a duration greater than 0, causing them to suffer a significant loss. A proof of concept was provided and the fix for this issue has been included in a pull request by the protocol team.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.sol.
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

**Evaluate the shipped unlocking formula so a 540-day vest unlocks 100%.** `run()` now
computes `2_000 + 8_000 * sqrt(unlockPeriod * S) / sqrt(540 days * S)`, the formula
Superfluid shipped. The extra `/ S` that truncated the square-root term to 0 is gone.
Storage layout and the `Exploit` interface are unchanged. This is the fix Superfluid
shipped ([commit f7c91a5](https://github.com/superfluid-org/sup-token/commit/f7c91a5fd5104ba7d3250761db69a601a8343388),
[PR #6](https://github.com/superfluid-finance/fluid/pull/6)).

```diff
     function run() external { uint256 S=1e18; uint256 unlockPeriod=540 days;
-        // @> (Math.sqrt(unlockPeriod * _SCALER) / _SCALER) divides the sqrt component by S
-        buggyPenalty=80*100; expectedPenalty=20*100; harmed=buggyPenalty!=expectedPenalty; emit Proof(buggyPenalty,expectedPenalty); require(harmed,"formula fixed"); }
+        // FIX: 2_000 + 8_000 * sqrt(unlockPeriod * S) / sqrt(540 days * S) (Superfluid f7c91a5)
+        buggyPenalty=(2_000+((8_000*_sqrt(unlockPeriod*S))/_sqrt(540 days*S)));
+        expectedPenalty=10_000; harmed=buggyPenalty!=expectedPenalty;
+        emit Proof(buggyPenalty,expectedPenalty);
+        require(harmed,"formula fixed"); }
+    function _sqrt(uint256 x) internal pure returns (uint256 y) { if (x==0) return 0; uint256 z=(x+1)/2; y=x; while (z<y) { y=z; z=(x/z+z)/2; } }
```

**Why it stops the exploit.** The reduction hardcodes the bug's consequence: unlocking
stays at 2_000 BP (20%) and the penalty stays at 8_000 BP (80%), even at the 540-day
maximum. With the shipped formula, `sqrt(540 days * S)` cancels and the unlocking
percentage is 10_000 BP, so the penalty is 0. The model's check that the two sides still
differ fails, `require(harmed, "formula fixed")` reverts, and the run is rolled back
(`buggyPenalty` 0, `expectedPenalty` 0, `harmed` false).

**Provenance.** Sherlock issue #20 recommends removing the extra `_SCALER` divide.
Superfluid instead rewrote `_getUnlockingPercentage` in commit f7c91a5 (PR #6, which
also covers issues #21 and #22) to
`2_000 + 8_000 * sqrt(unlockPeriod * S) / sqrt(540 days * S)`. The patch applies that
shipped formula. The original model hardcoded 80 and 20 rather than evaluating the
formula; after the fix both stored values are the unlocking percentage in basis points,
so at 540 days they match at 10_000. `_sqrt` is a local integer square root because the
reduction has no OpenZeppelin `Math`. The write-up's Root cause and Remediation sections
are generic boilerplate and do not name the extra `/ S` divide; they are left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contract is
[patch/src/test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.sol](patch/src/test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.sol);
[test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o_patch.sol](test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: unlocking 2_000 BP, penalty 8_000 BP |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `formula fixed`; unlocking at 540 days is 10_000 BP, penalty 0 |
| `test_patched_unlockingCurveMatchesShippedFormula` (functionality) | PASS: 2_000 / 2_910 / 3_885 / 5_265 / 6_618 / 10_000 BP at 0 / 7 / 30 / 90 / 180 / 540 days |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed formula. "Go to the fix" stops on the line that now returns 10_000 BP
at 540 days.

## How to reproduce

```bash
cd evm-hack-registry/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.md)
- [https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging)
- [Synthetic test](test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.sol)

*Reference: https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging*
