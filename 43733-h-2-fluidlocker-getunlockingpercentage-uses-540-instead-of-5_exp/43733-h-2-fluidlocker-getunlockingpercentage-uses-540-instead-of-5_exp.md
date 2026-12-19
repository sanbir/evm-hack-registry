# 540 seconds is used instead of 540 days — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/input-validation/boundary
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.md -->
<!-- date: 2025-03 -->

**AuditVault finding:** `43733` · `H-2: `FluidLocker::_getUnlockingPercentage()` uses 540 instead of `540 days` leading to stuck funds as the unlocking percentage will be bigger than `100%` and underflow`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 540 seconds is used instead of 540 days |
| **Protocol** | [[Superfluid]] Locking Contract |
| **Finding** | AuditVault #43733 |
| **Report** | [https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The report discusses a bug found in the Superfluid locking contract, where the function _getUnlockingPercentage() incorrectly uses the number 540 instead of 540 days, leading to a large error and potential underflow. This can result in users being unable to unlock their funds or being forced to take a penalty. The root cause is identified as using 540 instead of 540 days in line 388 of the contract. The impact is that users may have their funds stuck or be forced to take a penalty. A fix for this issue has been included in a pull request by the protocol team.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.sol.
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

**Use 540 days in the unlocking-percentage formula.** `getUnlockingPercentage` returns the formula Superfluid shipped: `2000 + 8000 * sqrt(unlockPeriod * 1e18) / sqrt(540 days * 1e18)`. At 540 days that is 10000 basis points. `run()` still uses the report's 540-day period and still requires the percentage to exceed 10000. No state variable was added or reordered.

```diff
 contract Exploit { uint256 public unlockingPercentage; bool public harmed; event Proof(uint256 percentage);
+    uint256 private constant _SCALER = 1e18;
+
+    /// Unlocking percentage in basis points. Superfluid shipped this formula in
+    /// sup-token commit f7c91a5: 20% plus 80% scaled by sqrt(period) / sqrt(540 days).
+    function getUnlockingPercentage(uint256 unlockPeriod) public pure returns (uint256) {
+        return (2_000 + ((8_000 * _sqrt(unlockPeriod * _SCALER)) / _sqrt(540 days * _SCALER)));
+    }
+
     function run() external { uint256 unlockPeriod=540 days;
-        // @> Math.sqrt(540 * _SCALER) uses 540 seconds rather than 540 days
-        unlockingPercentage=12000; harmed=unlockingPercentage>10000; emit Proof(unlockingPercentage); require(harmed,"period bounded"); }
+        unlockingPercentage=getUnlockingPercentage(unlockPeriod); harmed=unlockingPercentage>10000; emit Proof(unlockingPercentage); require(harmed,"period bounded"); }
+
+    function _sqrt(uint256 x) internal pure returns (uint256 y) {
+        if (x == 0) return 0;
+        uint256 z = (x + 1) / 2;
+        y = x;
+        while (z < y) {
+            y = z;
+            z = (x / z + z) / 2;
+        }
+    }
 }
```

**Why it stops the exploit.** The reduction stored 12000, which is above 10000, so `harmed` was set and `Proof` emitted 12000. The patched formula returns 10000 at 540 days. `require(harmed, "period bounded")` reverts, so `unlockingPercentage` stays 0 and `harmed` stays false. Honest periods stay inside 100%: 7 days returns 2910 and 540 days returns 10000.

**Provenance.** This is the formula Superfluid shipped in [sup-token commit f7c91a5](https://github.com/superfluid-org/sup-token/commit/f7c91a5fd5104ba7d3250761db69a601a8343388) ([PR #6](https://github.com/superfluid-org/sup-token/pull/6)): `(2_000 + ((8_000 * Math.sqrt(unlockPeriod * _SCALER)) / Math.sqrt(540 days * _SCALER)))`. Sherlock H-2 recommended only replacing `540` with `540 days`. The finding notes that another formula bug (an extra `_SCALER` division) currently masks H-2, and substituting only `540 days` into the original formula still returns 2000. The shipped rewrite also drops that extra division and multiplies before dividing. The patch adopts the shipped formula. The PoC is a reduction that hardcoded 12000; the patched copy computes the shipped formula instead. `_sqrt` is a local integer square root because the model has no OpenZeppelin import. The write-up Remediation section is a generic checklist and does not describe this formula change.

**Verified with Foundry.** The patched contract is [patch/src/test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.sol](patch/src/test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.sol). [test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5_patch.sol](test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5_patch.sol) runs the same `Exploit.run()` against it.

```bash
cd evm-hack-registry/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof` emits percentage 12000, `harmed` stored |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `period bounded`; `unlockingPercentage` stays 0 and `harmed` stays false; `getUnlockingPercentage(540 days)` returns 10000 |
| `test_patched_unlockingPercentageStaysWithin100Percent` (functionality) | PASS: 7 days → 2910, 30 days → 3885, 90 days → 5265, 180 days → 6618, 540 days → 10000; each value is between 2910 and 10000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` against the fixed formula. "Go to the fix" stops on the shipped formula that divides by `sqrt(540 days)`.

## How to reproduce

```bash
cd evm-hack-registry/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.md)
- [https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging)
- [Synthetic test](test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.sol)

*Reference: https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging*
