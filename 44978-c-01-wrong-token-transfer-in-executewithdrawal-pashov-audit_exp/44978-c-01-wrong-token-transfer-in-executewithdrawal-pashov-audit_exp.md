# Nexus: executeWithdrawal sends ETH and locks the deposited DAI

> **Vulnerability classes:** `vuln/logic/incorrect-state-transition` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 DAI locked in DepositUSD. The receiver gets no DAI and no ETH |
| **Vulnerable contract** | `DepositUSD.executeWithdrawal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Stablecoin withdrawal is an ETH value call |

## TL;DR

`DepositUSD.executeWithdrawal` pays a queued USD withdrawal with `call{value: amount}`. The contract holds DAI, not ETH. The call fails, `CallFailed` reverts, and the 1000 DAI never leaves the vault. The receiver's DAI and ETH balances stay zero.

## Background

Pashov Audit Group's 29 November 2024 Nexus review, finding C-01. Users deposit a stablecoin such as DAI or sDAI. `executeWithdrawal` is supposed to send that token back. The implementation forwards the stored amount as native value instead.

## The vulnerable code

```solidity
(bool success, bytes memory returndata) = _receiver.call{value: withdrawals[_receiver][_hash].amount, gas: 10000}(""); // @> VULN: sends ETH instead of the deposited USD token
// FIX: usd.transfer(_receiver, withdrawals[_receiver][_hash].amount);
if (!success) {
    if (returndata.length == 0) revert CallFailed();
```

The fixed path is `executeWithdrawalFixed`, which `usd.transfer`s the same amount. The control test pays the receiver 1000 DAI and leaves the vault empty.

## Root cause

The payout asset does not match the asset that was deposited. The amount field is reused as an ETH value. A vault that was never funded with ETH cannot complete the call, and the failure path reverts the whole withdrawal instead of transferring the token.

## Preconditions

- A user has queued a withdrawal of 1000 DAI. The DAI sits on `DepositUSD`.
- The caller is `strategyExecutor`.
- The contract's ETH balance is zero.

## Attack walkthrough

1. The user approves and queues 1000 DAI for a receiver.
2. The executor calls `executeWithdrawal`.
3. The sender check passes.
4. The contract attempts an ETH call of 1000. It has no ETH, so the call returns false.
5. Empty returndata becomes `CallFailed`. The DAI is not transferred.
6. After the revert is caught, the vault still holds 1000 DAI. The receiver holds none.

## Diagrams

```mermaid
flowchart TD
    A["User queues 1000 DAI"] --> B["Executor calls executeWithdrawal"]
    B --> C["VULN call sends ETH not DAI"]
    C --> D["Vault ETH balance is zero"]
    D --> E["CallFailed reverts the payout"]
    E --> F["1000 DAI stays locked in DepositUSD"]
```

## Impact

The depositor's 1000 DAI is locked. The intended receiver receives neither the stablecoin nor ETH. Every later call to the same function hits the same empty-ETH path, so the queued balance is not recoverable through `executeWithdrawal`. The fixed function transfers the DAI and clears the queue.

## Remediation

Transfer `usd` for `withdrawals[receiver][hash].amount`. Do not use the token amount as `call{value}`.

## Fix

**Pay the withdrawal in the deposited USD token, not ETH.** `executeWithdrawal` sends the queued
amount with `usd.transfer(_receiver, amount)` instead of a `call{value: amount}`, and reverts with
`CallFailed` if the transfer returns false. The executor check, the execution timestamp, the event,
the storage layout and the interface are unchanged.

```diff
     function executeWithdrawal(address _receiver, bytes32 _hash) external {
         if (msg.sender != strategyExecutor) revert IncorrectStrategyExecutor(msg.sender); // @beat:guard
-        (bool success, bytes memory returndata) = _receiver.call{value: withdrawals[_receiver][_hash].amount, gas: 10000}(""); // @> VULN: sends ETH instead of the deposited USD token
-        // FIX: usd.transfer(_receiver, withdrawals[_receiver][_hash].amount);
-        if (!success) {
-            if (returndata.length == 0) revert CallFailed(); // @beat:revert
-            assembly {
-                revert(add(32, returndata), mload(returndata))
-            }
-        }
+        bool success = usd.transfer(_receiver, withdrawals[_receiver][_hash].amount); // FIX: pay out the deposited USD token, not ETH
+        if (!success) revert CallFailed();
         withdrawals[_receiver][_hash].withdrawalExecutionTime = block.timestamp;
         emit WithdrawalCompleted(_receiver, _hash);
     }
```

**Why it stops the exploit.** The harm is the failed ETH call: the vault holds 1000 DAI and no ETH,
so `call{value: 1000e18}` fails and `CallFailed` reverts every payout. With the fix the payout is a
transfer of the DAI the vault holds. The executor's call succeeds, the receiver gets 1000 DAI and the
vault is left with 0. The run's own check that the withdrawal reverted then fails with
`withdrawal should revert`, and the run is rolled back. Replaying the same queue and execute calls
step by step, the receiver ends with 1000 DAI and DepositUSD with none.

**Provenance.** Pashov Audit Group's recommendation for C-01: reimplement `executeWithdrawal` to send
the correct token. The report cites a fixes-review commit (`df7a1d6`) in `Nexus-2023/NativeYield`,
but that repository is not public, so the code Nexus shipped could not be checked; the patch follows
the recommendation. It is the same transfer the PoC's `executeWithdrawalFixed` makes, applied to
`executeWithdrawal` itself, without clearing the stored amount (the original function does not
clear it either).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit.sol](patch/src/test/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit.sol);
[test/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit_patch.sol](test/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_executeWithdrawal_locks_dai` (control, original code) | PASS: withdrawal reverts, 1000 DAI locked in DepositUSD, receiver 0 DAI, vault 0 ETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdrawal should revert`; replaying queue + execute pays the receiver 1000 DAI, vault 0 DAI, no ETH moved, execution time recorded |
| `test_patched_executorPaysQueuedWithdrawalsInUsd` (functionality) | PASS: a non-executor caller reverts with `IncorrectStrategyExecutor`; two queued withdrawals pay 600 and 400 DAI to their receivers, record the execution time and emit `WithdrawalCompleted` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the `usd.transfer` that now pays the receiver.

## How to reproduce

```bash
cd 44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit_exp
forge test -vv
```

`test_executeWithdrawal_locks_dai` asserts the revert, a 1000 DAI balance on the vault, and a zero DAI balance on the receiver. `test_control_fixed_sends_dai` asserts the token transfer pays the receiver. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md
- Blamed function: `DepositUSD.executeWithdrawal`, as quoted in the finding. The surrounding queue is the minimum scaffolding that gives the call a DAI balance to lock.
