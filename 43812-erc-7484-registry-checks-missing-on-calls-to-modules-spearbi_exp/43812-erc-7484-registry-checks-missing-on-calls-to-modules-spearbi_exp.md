# Biconomy Nexus — a fallback call skips the ERC-7484 registry and an unregistered module moves the tokens

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 tokens moved from the account to a fallback module whose attestation was revoked |
| **Vulnerable contract** | `NexusAccount._fallback` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Module execution skips `withRegistry` |

## TL;DR

Nexus checks the ERC-7484 registry when a fallback module is installed and when an executor calls `executeFromExecutor`. It does not check the registry when a call falls through to an installed handler. After attesters revoke that handler, a sweep selector still reaches `handler.call`. The handler calls back into the account and the account transfers 1000 tokens to the handler. The fixed fallback calls `_checkRegistry` first. The same sweep reverts with `ERC7484: threshold not met`, and the 1000 tokens stay on the account.

## Background

Spearbit reviewed Biconomy Nexus in October 2024. The account lets the owner opt in to an ERC-7484 registry. `withRegistry` calls `_checkRegistry`, which calls `registry.check` and reverts when the attestation threshold is not met. That modifier is on module installation and on `executeFromExecutor`. `ModuleManager._fallback` looks up the handler for `msg.sig` and calls it. There is no registry check on that path, or on the hook and validator execution paths the report names.

This reduction keeps the handler call and `_checkRegistry`. The hook `preCheck` and the ERC-2771 calldata suffix from the production `_fallback` are omitted. They do not decide whether the registry is consulted. The registry is set, so the missing check is not the "registry address is zero" skip inside `_checkRegistry`.

## The vulnerable code

```solidity
function _fallback(bytes calldata callData) internal {
    bool success;
    bytes memory result;
    address handler = fallbacks[msg.sig];
    if (handler != address(0)) {
        // @> VULN: handler is called with no _checkRegistry(handler, MODULE_TYPE_FALLBACK)
        (success, result) = handler.call(callData);
        if (!success) {
            assembly {
                revert(add(result, 0x20), mload(result))
            }
        }
    }
}
```

The check the executor path already uses, and that the fallback should use before the call:

```solidity
function _checkRegistry(address module, uint256 moduleType) internal view {
    IERC7484 moduleRegistry = registry;
    if (address(moduleRegistry) != address(0)) {
        // this will revert if attestations / threshold are not met
        moduleRegistry.check(module, moduleType);
    }
}
```

```diff
     address handler = fallbacks[msg.sig];
     if (handler != address(0)) {
+        _checkRegistry(handler, MODULE_TYPE_FALLBACK);
         (success, result) = handler.call(callData);
```

## Root cause

Installation and executor entry go through `withRegistry`. Fallback dispatch does not. Revoking an attestation updates the registry only. The account's `fallbacks` map still holds the module, and `_fallback` treats a non-zero handler as sufficient. `moduleExecute` then trusts `msg.sender == fallbackHandler` and transfers tokens. That trust was supposed to be re-checked against the registry on every use.

## Preconditions

- The account's `registry` is set. The owner opted in.
- The handler was attested at install time. In this block the registry revokes it before the sweep.
- `fallbacks[sweep.selector]` is still the handler.
- The account holds 1000 tokens.

## Attack walkthrough

1. `registry.revoke` clears the handler's attestation.
2. The exploit calls the account with `sweep(token, 1000 ether)`. The account has no such function, so `fallback` runs.
3. `_fallback` loads the handler and calls it. `_checkRegistry` does not run.
4. The handler's `sweep` calls `moduleExecute` on the account. The account transfers 1000 tokens to the handler.
5. The handler holds 1000 tokens. The account holds 0. The handler is still unattested.

## Diagrams

```mermaid
flowchart TD
    A["Attesters revoke the fallback module"] --> B["Caller sends sweep to the account"]
    B --> C["Fallback calls the handler and skips the registry"]
    C --> D["Handler calls moduleExecute"]
    D --> E["Account transfers 1000 tokens to the unregistered module"]
```

## Impact

The unregistered module receives 1000 tokens that were held by the account. The registry was configured and the module was not attested, which is exactly the condition `registry.check` rejects. The control account runs `_checkRegistry` before the same `handler.call`. The sweep reverts with `ERC7484: threshold not met`. The account still holds 1000 tokens and the module holds 0.

## PoC

```bash
cd 43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi_exp
forge test -vv
```

`test_exploit_unregistered_module_moves_tokens` asserts the handler holds 1000 tokens, the account holds 0, and the handler is not attested. `test_control_registry_check_reverts` asserts the fixed fallback reverts with `ERC7484: threshold not met` and both balances are unchanged.

## Fix

**Check the ERC-7484 registry before calling a fallback handler.** `_fallback` now calls `_checkRegistry(handler, MODULE_TYPE_FALLBACK)` before `handler.call`. `NexusAccount` also gets the same `_checkRegistry` helper the reduction already used on `NexusAccountFixed`. Storage layout and the external interface stay the same. Spearbit recommended this check ([report](https://cdn.cantina.xyz/reports/Biconomy-Spearbit-Security-Review-October-2024.pdf), finding 5.1.4).

```diff
         if (handler != address(0)) {
-            // @> VULN: handler is called with no _checkRegistry(handler, MODULE_TYPE_FALLBACK)
+            // FIX: re-check the ERC-7484 registry before calling the installed handler
+            _checkRegistry(handler, MODULE_TYPE_FALLBACK);
             (success, result) = handler.call(callData);
             if (!success) {
                 assembly {
                     revert(add(result, 0x20), mload(result))
                 }
             }
             emit HandlerCalled(handler);
         }
     }
+
+    function _checkRegistry(address module, uint256 moduleType) internal view {
+        IERC7484 moduleRegistry = registry;
+        if (address(moduleRegistry) != address(0)) {
+            // this will revert if attestations / threshold are not met
+            moduleRegistry.check(module, moduleType);
+        }
+    }
 }
```

**Why it stops the exploit.** The attack revokes the handler, then sends `sweep` so fallback forwards to that module. With the fix, `_checkRegistry` runs first. `registry.check` sees the revoked attestation and reverts with `ERC7484: threshold not met`. `handler.call` never runs, `moduleExecute` never pays the module, and `run()` reverts with `unregistered module call failed`. The handler holds 0 tokens and the account still holds 1000. An attested handler still serves the same sweep.

**Provenance.** Spearbit recommended calling `_checkRegistry(handler)` before the fallback handler. Biconomy opened [PR 151](https://github.com/bcnmy/nexus/pull/151) with that line, then closed it unmerged. The report's retest text says the check was added to the hook and fallback, but `ModuleManager._fallback` at the named retest commit `773943fb` and on later `main` still calls the handler with no registry check. The patch applies the recommendation to this PoC's `NexusAccount._fallback`. Hook and validator paths are outside this model.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi.sol](patch/src/test/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi.sol); [test/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi_patch.sol](test/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unregistered_module_moves_tokens` (control, original code) | PASS: handler holds 1000 tokens, account holds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `unregistered module call failed`; handler holds 0, account keeps 1000 |
| `test_patched_attestedHandlerStillSweeps` (functionality) | PASS: an attested handler still receives the 1000 tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed account. "Go to the fix" stops on the `registry.check` call that now reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Biconomy-Spearbit-Security-Review-October-2024.pdf
- Reviewed source: https://github.com/bcnmy/nexus/blob/main/contracts/base/ModuleManager.sol
