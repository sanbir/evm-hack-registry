# EYWA EscrowManager reentrancy — AuditVault 44334

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44334.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/state-update

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 44334 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/44334-eywa-escrow-reentrancy.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

Escrow performs the external receiver callback before its accounting transition, allowing nested withdrawals.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/44334-eywa-escrow-reentrancy.sol](test/44334-eywa-escrow-reentrancy.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Put a nonReentrant lock on withdraw.** `withdraw()` now takes a reentrancy lock on entry and releases it on exit. This is the fix EYWA shipped
([MixBytes report, finding 4](https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#4-reentrancy-in-escrowmanager)):
OpenZeppelin `ReentrancyGuard` with `nonReentrant` on `EscrowManager.createLock`, `deboost` and `withdraw`. The lock is one new state variable appended after `withdrawals`; the callback-before-accounting order of this reduction is unchanged, and the external interface stays the same.

```diff
-    uint256 public withdrawals; function withdraw(address receiver) external { withdrawals++; if (withdrawals < 3) IReceiver(receiver).onWithdraw(); }
+    uint256 public withdrawals; function withdraw(address receiver) external nonReentrant { withdrawals++; if (withdrawals < 3) IReceiver(receiver).onWithdraw(); }
+
+    // FIX: the reentrancy lock EYWA added (OpenZeppelin ReentrancyGuard), appended after existing state.
+    error ReentrancyGuardReentrantCall();
+    uint256 private _status;
+
+    modifier nonReentrant() {
+        if (_status == 1) revert ReentrancyGuardReentrantCall();
+        _status = 1;
+        _;
+        _status = 0;
+    }
```

**Why it stops the exploit.** The attack needs a nested `withdraw()` from `onWithdraw()` while the outer call is still running. The outer call now holds the lock during the callback, so the nested call reverts with `ReentrancyGuardReentrantCall()`. The revert unwinds `attack()`: `withdrawals` stays 0 and `success` stays false. Honest receivers that do not re-enter still complete a withdraw, and a later call is not blocked.

**Provenance.** MixBytes recommended Checks-Effects-Interactions, a reentrancy guard, or transfers that do not callback. EYWA added OpenZeppelin `ReentrancyGuard` and marked `createLock`, `deboost` and `withdraw` `nonReentrant` (report: fixed in GitLab commit `4f2b045c507ec910a963cc516e0bc36b183a15cc`). The live `EscrowManager` at `0xdCa5d16ac3708658ECc971d3AeE5d5CD6e5E1faD` on Arbitrum inherits `ReentrancyGuard` and uses `nonReentrant` on those functions. This reduction has only `withdraw` as an entry point, so the lock goes there. It is written inline (values 0/1 instead of OpenZeppelin's 1/2, so no constructor change is needed) with OpenZeppelin's error name.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44334-eywa-escrow-reentrancy.sol](patch/src/test/44334-eywa-escrow-reentrancy.sol);
[test/44334-eywa-escrow-reentrancy_patch.sol](test/44334-eywa-escrow-reentrancy_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: nested withdraws drive `withdrawals` to 3 and `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `ReentrancyGuardReentrantCall()`; `withdrawals` stays 0 |
| `test_patched_honestWithdrawStillWorks` (honest receiver) | PASS: two separate withdraws leave `withdrawals` at 1 then 2 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the locked `withdraw()`. "Go to the fix" stops on the nested `withdraw()` call that now reverts.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44334.md
- Original report: https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#4-reentrancy-in-escrowmanager
- Synthetic reduction: test/44334-eywa-escrow-reentrancy.sol (local reduction)

*Reference: [AuditVault finding 44334](https://github.com/Auditware/AuditVault/blob/main/findings/44334.md)*
