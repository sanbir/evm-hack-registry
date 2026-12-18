# Non-existent module delegatecall appears successful — unchecked target

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/input-validation/missing
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to.md -->
<!-- date: 2021-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Batches silently skip a module call and continue with stale state |
| **Vulnerable contract** | `Ladle.moduleCall` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Ladle` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-06 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Delegatecall lacks code-existence validation |

## TL;DR

`delegatecall` to an EOA or destroyed contract returns true. Ladle's module registry can therefore mark a no-code address as valid and report a successful module execution that did nothing.

## Background

Yield V2's Ladle exposes both batched self-calls and registered module calls. The audit warns that neither path checks `extcodesize` before delegating.

## The vulnerable code

```solidity
(bool success, bytes memory ret) = module.delegatecall(data); // @> no code check
require(success, "module failed");
```

## Root cause

The registry's boolean membership check is treated as proof of executable code; the EVM's empty-account delegatecall behavior is ignored.

## Preconditions

- An administrator registers an incorrect or later-destroyed module address.
- A user invokes `moduleCall` or a batch containing it.

## Attack walkthrough

1. `Exploit` registers `0xBEEF` as a module.
2. `moduleCall` delegates to the no-code account and gets `(true, "")`.
3. The `Proof` event at [output.txt:375](output.txt) records the false success.

## Diagrams

```mermaid
flowchart TD
    A[Bad module address] --> B[Ladle.delegatecall]
    B --> C[true + empty returndata]
    C --> D[Batch continues without module effects]
```

## Remediation

Require `module.code.length > 0` before every delegatecall and document that selfdestruct/non-deployed modules cannot be treated as successful targets.

## Fix

**Check that the module has code before the delegatecall.** `moduleCall` gains one
`require(module.code.length > 0, ...)` between the registry check and the delegatecall. It
replaces a comment line, so no other line moves; the storage layout, the interface and
`addModule` are unchanged.

```diff
     function moduleCall(address module, bytes calldata data) external payable returns (bytes memory result) {
         require(modules[module], "unregistered");
-        // @> delegatecall to an EOA/non-existent address returns true and empty data.
+        require(module.code.length > 0, "module has no code"); // FIX: contract existence check before delegatecall
         (bool success, bytes memory ret) = module.delegatecall(data);
         require(success, "module failed");
         successfulCalls += 1;
```

**Why it stops the exploit.** The bug is the false success: a delegatecall to `0xBEEF`, which
has no code, returns `(true, "")`, and `moduleCall` counts it as a module execution
(`successfulCalls` = 1). With the fix, `moduleCall` reverts with `module has no code` before it
delegates, so the exploit's low-level call returns `ok = false`, `Proof` shows `false, 0`, and
the run's check that the bad module was reported as a success (`require(ok && successfulCalls == 1)`)
reverts with `nonexistent module was rejected`. Because the check runs at call time, not at
registration, it also catches a module that loses its code after it was registered.

**Provenance.** Trail of Bits' short-term recommendation for TOB-YP2-001: a contract existence
check before the delegatecall. The report's Detailed Fix Log marks the finding *Partially fixed*
(vault-v2 commit `e46a3ae`): Yield documented that `addModule` should only be given contracts
that cannot self-destruct, but did not add the check to `moduleCall`. The patch applies the
recommendation itself. The Remediation section above also asks for documentation; that part is
not code and is not in the patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to.sol](patch/src/test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to.sol);
[test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to_patch.sol](test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the call into `0xBEEF` returns `ok = true` and `successfulCalls` = 1 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `nonexistent module was rejected`; on the same state `moduleCall(0xBEEF, "")` reverts with `module has no code` and `successfulCalls` stays 0 |
| `test_patched_registeredModuleStillWorks` (functionality) | PASS: a registered module with code returns its data (21 → 42, 5 → 10) and is counted (2 calls); a reverting module still fails with `module failed`; an unregistered one with `unregistered` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Ladle. The Ladle is created during the run and has no source view,
so "Go to the fix" stops on the exploit's call into `moduleCall`, which now returns `ok = false`;
"View the fix" shows the added check.

## How to reproduce

```bash
cd evm-hack-registry/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to.md)
- [Trail of Bits Yield V2 review](https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf)
- [Synthetic test](test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf*
