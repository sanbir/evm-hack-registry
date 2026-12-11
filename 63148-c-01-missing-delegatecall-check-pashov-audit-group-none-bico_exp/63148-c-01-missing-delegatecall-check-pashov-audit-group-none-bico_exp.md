# Biconomy Composability — [C-01] Missing DelegateCall check

> **Vulnerability classes:** vuln/access-control/missing-guard · ownership-takeover · missing-modifier

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico_exp.sol](test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico.md -->
<!-- date: 2025-03 -->

**AuditVault taxonomy:** `severity/high` · `sector/account` · `sector/staking` · `platform/pashov` · `missing-modifier` · `ownership-takeover` · `cross-protocol` · `access-roles` · `blast-radius/cross-protocol`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — direct call runs unrestricted composed executions / storage writes as the module |
| **Protocol** | Biconomy Composability — `ComposableExecutionModule` |
| **Vulnerable code** | `executeComposableDelegateCall` lacks `require(THIS_ADDRESS != address(this))` |
| **Bug class** | Missing delegatecall-only guard on module entrypoint |
| **Finding** | Pashov Audit Group · BiconomyComposability 2025-03-22 · #63148 |
| **Report** | [Pashov review](https://github.com/pashov/audits/blob/master/team/md/BiconomyComposability-security-review_2025-03-22.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `executeComposableDelegateCall` is meant only via smart-account `CALLTYPE_DELEGATECALL`.
2. There is no check that `address(this)` differs from the module’s immutable deployment address.
3. Anyone can call the function directly on the module and run composed calls (e.g. `writeStorage`).
4. Shared storage for account namespaces can be corrupted; combined with executor paths this enables unrestricted account operations.

---

## The vulnerable code

```solidity
function executeComposableDelegateCall(ComposableExecution[] calldata executions) external {
    // FIX: require(THIS_ADDRESS != address(this), "NotAllowed");
    _executeComposable(executions); // @> VULN: missing delegatecall-only guard
}
```

---

## Root cause

The function relies on a documentation convention (“expected to be called via delegatecall”) instead of an on-chain identity check. Direct `CALL` keeps `address(this) == module`, so module-privileged composed logic runs for arbitrary callers.

## Preconditions

- Module deployed and (in the full system) installed on target smart accounts / sharing Storage.
- Attacker can craft `ComposableExecution[]` payloads (e.g. `writeStorage`).

## Attack walkthrough

1. Read target storage slot under account namespace (initially 0).
2. Build a composed execution targeting `Storage.writeStorage(slot, 420, account)`.
3. Call `executeComposableDelegateCall` **directly** on the module (no account, no delegatecall).
4. Slot is overwritten to 420 under the module’s write path.

## Diagrams

```mermaid
sequenceDiagram
    participant Attacker
    participant Module as ComposableExecutionModule
    participant Storage
    Attacker->>Module: executeComposableDelegateCall(writeStorage)
    Note over Module: no THIS_ADDRESS check
    Module->>Storage: writeStorage(slot, 420, account)
    Storage-->>Attacker: namespace corrupted
```

## Impact

Unauthorized storage manipulation and, via `executeFromExecutor` paths in the full system, unrestricted operations on smart accounts that installed the module.

## Fix

**Reject direct calls to executeComposableDelegateCall.** `executeComposableDelegateCall()` now
starts with `require(THIS_ADDRESS != address(this), "DelegateCallOnly")`. The module already records
its own address in the immutable `THIS_ADDRESS` at deployment, so the check passes only when a smart
account runs the module's code via delegatecall (there `address(this)` is the account) and fails on a
direct CALL to the module. Nothing else changes: no storage, no interface, no other function. This is
the fix Biconomy shipped in the fixes-review commit
[c42ded5](https://github.com/bcnmy/composability/blob/c42ded55cf153ada71c4ab50edd7a963af79b8a6/contracts/ComposableExecutionModule.sol#L64-L67)
of `bcnmy/composability`.

```diff
     function executeComposableDelegateCall(ComposableExecution[] calldata executions) external {
-        // FIX: require(THIS_ADDRESS != address(this), "NotAllowed");
-        _executeComposable(executions); // @> VULN: missing require(THIS_ADDRESS != address(this)) — direct CALL allowed; attacker runs composed ops as the module
+        require(THIS_ADDRESS != address(this), "DelegateCallOnly"); // FIX: a direct CALL to the module is rejected; only an account delegatecall passes
+        _executeComposable(executions);
     }
```

**Why it stops the exploit.** The attack calls `executeComposableDelegateCall` directly on the module,
so the code runs in the module's own context and `address(this) == THIS_ADDRESS`. The require fails
with `DelegateCallOnly` before `_executeComposable` sends anything: the composed `writeStorage` never
runs, `run()` reverts, and the account-namespace slot B stays 0 instead of becoming 420.

**Provenance.** Pashov recommended `require(THIS_ADDRESS != address(this), NotAllowed())`; Biconomy
shipped the same check with the error `DelegateCallOnly()`
([fixed module](https://github.com/bcnmy/composability/blob/c42ded55cf153ada71c4ab50edd7a963af79b8a6/contracts/ComposableExecutionModule.sol),
the fixes-review commit named in the
[Pashov report](https://github.com/pashov/audits/blob/master/team/md/BiconomyComposability-security-review_2025-03-22.md)).
The patch uses the string reason `"DelegateCallOnly"` instead of a custom error, so no new error
declaration shifts the file's line numbers (`require` with a custom error also needs solc 0.8.26+;
the PoC pins `^0.8.24`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico.sol](patch/src/test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico.sol);
[test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico_patch.sol](test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_directCallCorruptsStorage` (control, original code) | PASS: direct call writes 420 into the account's slot (was 0) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DelegateCallOnly`; slot stays 0 |
| `test_patched_directCallFromAnyoneReverts` | PASS: a direct call from any other address reverts the same way |
| `test_patched_accountDelegatecallStillWorks` (functionality) | PASS: an account that delegatecalls the module writes 420 into its own namespace |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the new `require`, which reverts the
direct call.

## Sources

- [AuditVault finding #63148](https://github.com/Auditware/AuditVault/blob/main/findings/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico.md)
- [Pashov BiconomyComposability security review 2025-03-22](https://github.com/pashov/audits/blob/master/team/md/BiconomyComposability-security-review_2025-03-22.md)
- Reduced source: `ComposableExecutionModule.executeComposableDelegateCall` (Pashov report)
