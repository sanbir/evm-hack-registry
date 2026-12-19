# Maia DAO — User may underpay for remote call ExecutionGas (missing Anycall premium)

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t_exp.sol](test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — minExecCost omits premium; Anycall charges gasprice+premium; premium gap drains shared execution budget |
| **Protocol** | Maia DAO |
| **Finding** | Code4rena · reporter **xuwinnie** |
| **Report** | [https://code4rena.com/reports/2023-05-maia](https://code4rena.com/reports/2023-05-maia) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. _payExecutionGas deposits gasprice * gas only.\n2. Anycall charges (gasprice+premium)*gas.\n3. Gap taken from other users shared executionBudget.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

minExecCost omits premium; Anycall charges gasprice+premium; premium gap drains shared execution budget

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.md)
- [Code4rena report](https://code4rena.com/reports/2023-05-maia)
- Reduced synthetic: `test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.sol` (C2 local-deploy)

## Fix

**Include Anycall's premium in the execution-gas deposit.** `_payExecutionGas` now sets `minExecCost` to `(gasPrice + anycallConfig.premium()) * gasUsedEstimate`, the same unit price Anycall bills in `chargeFeeOnDestChain` (`gasUsed * (gasprice + premium)`). Storage layout and the external interface are unchanged.

```diff
-/// @notice Reduced RootBridgeAgent — underpays minExecCost (missing premium).
+/// @notice Reduced RootBridgeAgent — minExecCost includes Anycall's premium.
 ///         Uses an explicit gasprice so the PoC is deterministic offline and in-browser.

-    /// @dev VERBATIM bug shape: minExecCost ignores premium.
+    /// @dev minExecCost matches Anycall chargeFeeOnDestChain: gasUsed * (gasprice + premium).
     function _payExecutionGas(uint256 _initialGas) internal {
         uint256 gasUsedEstimate = MIN_EXECUTION_OVERHEAD + _initialGas;
-        uint256 minExecCost = gasPrice * gasUsedEstimate; // @> VULN: missing + premium (Anycall charges gasprice+premium)
-        // FIX: uint256 minExecCost = (gasPrice + anycallConfig.premium()) * gasUsedEstimate;
+        uint256 minExecCost = (gasPrice + anycallConfig.premium()) * gasUsedEstimate;

         lastMinExecCost = minExecCost;
         lastDeposited = minExecCost;
```

**Why it stops the exploit.** `run()` still seeds a shared budget of 1 ETH, then funds the agent with `150_000 gwei` (`1 gwei * 150_000`) and calls `remoteEntry(100_000)`. The patched cost of that call is `1_650_000 gwei` (`(1 gwei + 10 gwei) * 150_000`). `depositBudget` tries to forward the larger amount from the agent's balance and reverts with empty revert data. The seed rolls back with the call: the Anycall contract's balance and `executionBudget` stay 0, and `stolenFromShared` stays 0. On the original code the same call deposits `150_000 gwei` (`150000000000000` wei) and the following charge is `1_650_000 gwei` (`1650000000000000` wei), so the premium gap of `1_500_000 gwei` (`1500000000000000` wei, `150_000 * 10 gwei`) is taken from the shared budget. An honest `remoteEntry` funded with the full `1_650_000 gwei` deposits that amount, and a later charge of the same size leaves a pre-existing 1 ETH shared budget at `1000000000000000000` wei.

**Provenance.** The formula is the Code4rena recommendation for [H-14](https://github.com/code-423n4/2023-05-maia-findings/issues/612): `minExecCost = (tx.gasprice + premium) * gas`, with `premium()` read from `AnycallV7Config`. Maia confirmed the finding. 0xBugsy wrote on 31 Jul 2023 that Anycall gas accounting would stay as it was because that section was moving to LayerZero, and there is no fix commit. This agent takes `gasPrice` from its constructor (the synthetic stand-in for `tx.gasprice`) and reads `anycallConfig.premium()`. On `RootBridgeAgent`, a shortfall in `_payExecutionGas` calls `_forceRevert()`, which withdraws the agent's Anycall execution budget so the later charge fails with "no enough budget". This PoC has no deposited-gas balance, so the shortfall reverts on the replenish when the value exceeds the agent's ETH. The finding also names `_payFallbackGas` and `BranchBridgeAgent`; this PoC does not deploy them.

**Verified with Foundry.** The patched copy is [patch/src/test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.sol](patch/src/test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.sol). [test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t_patch.sol](test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t_patch.sol) runs the same `Exploit.run` against it. The control is `test_underpay_drains_shared_budget` in the original test. Run from this folder:

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_underpay_drains_shared_budget` (control, original code) | PASS: deposited `150000000000000`, charged `1650000000000000`, stolen premium gap `1500000000000000` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; shared budget `0`; stolen gap `0`; the 2 ETH call value is returned |
| `test_patched_fullPaymentCoversCharge` (honest payment) | PASS: `1650000000000000` wei deposited and charged; shared budget stays `1000000000000000000` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed agent. "Go to the fix" stops on the `minExecCost` line that now adds `premium`; the replenish on the next line reverts.
