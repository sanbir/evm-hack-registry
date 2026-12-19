# Maia DAO — Adversary can poison depositNonce via retrieveDeposit and lock user deposits

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr_exp.sol](test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Permissionless retrieveDeposit marks future nonce executed; user deposit of 1000 DEP locked on branch |
| **Protocol** | Maia DAO |
| **Finding** | Code4rena · reporter **xuwinnie** |
| **Report** | [https://code4rena.com/reports/2023-05-maia](https://code4rena.com/reports/2023-05-maia) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. Attacker calls retrieveDeposit(60) with no ownership check.\n2. Root marks nonce 60 executed.\n3. User deposit with nonce 60 is rejected on root; tokens locked on branch.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

Permissionless retrieveDeposit marks future nonce executed; user deposit of 1000 DEP locked on branch

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.md)
- [Code4rena report](https://code4rena.com/reports/2023-05-maia)
- Reduced synthetic: `test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.sol` (C2 local-deploy)

## Fix

**Reject retrieveDeposit unless the caller owns that deposit.** `retrieveDeposit` now reverts with `NotDepositOwner` unless `msg.sender` is `getDeposit[_depositNonce].owner`. The check runs before the flag `0x08` send. Storage layout and the function signature are unchanged. This is the fix Maia shipped ([eco-c4-contest branch 183-492-688-869](https://github.com/Maia-DAO/eco-c4-contest/blob/183-492-688-869/src/ulysses-omnichain/BranchBridgeAgent.sol)).

```diff
-    /// @dev VERBATIM — no owner check (the bug).
+    error NotDepositOwner();
+
+    /// @dev Only the deposit's owner may retrieve it.
     function retrieveDeposit(uint32 _depositNonce) external payable {
+        //Check if deposit belongs to message sender
+        if (getDeposit[_depositNonce].owner != msg.sender) revert NotDepositOwner();
+
         //Encode Data for cross-chain call.
         bytes memory packedData = abi.encodePacked(
             bytes1(0x08),
             _depositNonce,
             uint128(0),
             uint128(0)
         );
         //Update State and Perform Call
         _sendRetrieveOrRetry(packedData);
-        // FIX: require(msg.sender == getDeposit[_depositNonce].owner, "not owner");
     }
```

**Why it stops the exploit.** `run()` calls `retrieveDeposit(60)` while the branch nonce is still 50, so nonce 60 has no owner. The new check reverts with `NotDepositOwner` before `RootBridgeAgent.anyExecute`. `executionHistory[60]` stays false, the branch balance stays 0 DEP, and the victim still holds 1000 DEP. The later deposit in `run()` never executes.

**Provenance.** Code4rena H-08 recommended the same owner comparison `retryDeposit` already used. Maia shipped `if (getDeposit[_depositNonce].owner != msg.sender) revert NotDepositOwner();` before the cross-chain send. The contest contract imports `NotDepositOwner`; this reduction declares it on `BranchBridgeAgent`. The comparison and its place in the function match the shipped fix. A comment in the synthetic source put a `require` after `_sendRetrieveOrRetry`, which would run only after the nonce was already marked; that order is not used.

**Verified with Foundry.** The patched copy is
[patch/src/test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.sol](patch/src/test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.sol);
[test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr_patch.sol](test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr_patch.sol)
runs the same `Exploit` against it. From the registry folder:

```bash
cd 26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_poison_nonce_locks_user_deposit` (control, original code) | PASS: branch locked DEP 1000000000000000000000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotDepositOwner`; branch DEP 0; victim DEP 1000000000000000000000 |
| `test_patched_ownerRetrieveAndDepositBridges` (owner retrieve and an unpoisoned deposit) | PASS: nonce 60 bridges 1000 DEP; owner `retrieveDeposit` reaches root (`already executed tx`); a stranger reverts with `NotDepositOwner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed branch. "Go to the fix" stops on the owner check that reverts with `NotDepositOwner`.
