# Kinetiq deactivateValidator leaves 1,000 HYPE on the validator

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 HYPE stays on the validator. The control pays 1,000 to the staking manager |
| **Vulnerable contract** | `StakingManager.deactivateValidator` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Deactivate records a request and never withdraws |

## TL;DR

`deactivateValidator` stores a rebalance request for the validator's balance and sets `active` to false. It never calls `processValidatorWithdrawals`. After deactivating a validator that holds 1,000 HYPE, the validator still holds 1,000 and the staking manager holds 0. The control calls the withdraw in the same function and the manager receives 1,000.

## The vulnerable code

```solidity
if (bal > 0) {
    // @> VULN: a rebalance request is stored and the validator balance is never withdrawn.
    requested = bal;
}
active = false;
```

The control then calls `processValidatorWithdrawals`, which pushes the balance to the manager.

## Root cause

The withdrawal request is only an accounting record. The HYPE sits on the validator account. Later closes of that request need the tokens to already be in the staking manager, and they revert because the manager balance is still zero.

## Attack walkthrough

1. The validator is funded with 1,000 HYPE.
2. `deactivateValidator` sets `requested` to 1,000 and clears `active`.
3. No transfer runs. The validator balance is still 1,000. The manager balance is 0.
4. The control manager deactivates and calls `processValidatorWithdrawals`.
5. The control validator pushes 1,000 HYPE to its manager and ends at 0.

## Diagrams

```mermaid
flowchart TD
    A["Validator holds 1000 HYPE"] --> B["deactivateValidator stores a request"]
    B --> C["active is set false"]
    C --> D["No withdraw runs"]
    D --> E["1000 HYPE stays on the validator"]
    E --> F["Control processValidatorWithdrawals pays 1000 to the manager"]
```

## Impact

1,000 HYPE is stuck on the deactivated validator. The staking manager cannot complete the rebalance it just recorded. The control path delivers that 1,000 to the manager.

## Fix

**Withdraw the validator's balance when it is deactivated.** `deactivateValidator` now always
calls `processValidatorWithdrawals()` after recording the rebalance request; the
`pullOnDeactivate` flag no longer gates it. Nothing else changes: the storage layout (the
`pullOnDeactivate` variable stays, unused by deactivate), the interface and
`processValidatorWithdrawals` are as before.

```diff
         if (bal > 0) {
-            // @> VULN: a rebalance request is stored and the validator balance is never withdrawn.
+            // FIX: the rebalance request stored here is backed by the withdrawal below.
             requested = bal;
         }
         active = false;
-        if (pullOnDeactivate) {
-            processValidatorWithdrawals();
-        }
+        // FIX: always withdraw the validator balance to the manager (audit recommendation);
+        // pullOnDeactivate no longer gates it.
+        processValidatorWithdrawals();
     }
```

**Why it stops the exploit.** The harm is a request for 1,000 HYPE with the 1,000 HYPE still on
the validator and 0 in the staking manager. With the fix, the same `deactivateValidator` call
has the validator push its 1,000 HYPE to the manager, so `withdrawn` is 1,000e18, the validator
holds 0 and the manager holds 1,000e18. The run's check that nothing was withdrawn
(`require(manager.withdrawn() == 0)`) reverts with `vuln withdrew` and the run is rolled back.
Funding and deactivating the patched manager again outside the run leaves 0 on the validator and
1,000e18 in the manager.

**Provenance.** Pashov Audit Group's recommendation for H-02: call
`processValidatorWithdrawals()` from `deactivateValidator()`
([report](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)).
The report gives no per-finding fix status, only a fixes-review commit in Kinetiq's private
repository. Kinetiq's later public code
([code-423n4/2025-04-kinetiq](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/ValidatorManager.sol))
took a different route: `deactivateValidator` no longer creates a rebalance request at all, and
`rebalanceWithdrawal` records the request and calls `processValidatorWithdrawals` together. This
PoC's model has no `rebalanceWithdrawal` and measures the harm as the balance left on the
validator after deactivation, so the patch follows the audit recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator.sol](patch/src/test/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator.sol);
[test/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator_patch.sol](test/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deactivate_leaves_1000` (control, original code) | PASS: 1,000e18 left on the validator, manager received 0, control manager received 1,000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `vuln withdrew`; after fund + deactivate the validator holds 0, the manager 1,000e18, `requested` and `withdrawn` are both 1,000e18 |
| `test_patched_deactivateWithdrawsOnce` (functionality) | PASS: a `pullOnDeactivate` manager is paid 1,000e18 once, an empty validator deactivates with no request, a second deactivate reverts with `inactive` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the withdrawal that
`deactivateValidator` now makes (the via-IR compiler inlines `processValidatorWithdrawals`, so the
step shows on its `push` call).

## PoC

```bash
cd 58610-h-02-validatormanager-missing-fund-withdrawal-from-validator_exp
forge test -vv
```

`test_exploit_deactivate_leaves_1000` asserts the validator still holds 1,000e18, the manager received 0, and the control manager received 1,000e18.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md
