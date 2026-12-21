# Etherspot — an outsider userOp moves 1000 GLUE

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/access-control/missing-check · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is_exp.sol](test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is.md -->
<!-- date: 2025-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a caller who never installed the module moves **1000 GLUE** out of a wallet that did |
| **Protocol** | Etherspot `CredibleAccountModule` |
| **Vulnerable code** | `validateUserOp` |
| **Bug class** | The validator does not authenticate its caller |
| **Finding** | Shieldify — Credible Account Module, July 2025 · id 61412 / H-02 |
| **Report** | [Etherspot-CredibleAccountModule-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is.md) |
| **Status** | Fixed by Etherspot. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`onInstall` sets `validatorInitialized[msg.sender]` when a wallet installs the module as a validator. `validateUserOp` never reads that flag. It checks the signature length, recovers the session key from the first 20 bytes, checks that the key is bound to the userOp wallet, and then `transferFrom`s the amount. An outsider who did not install the module submits that userOp and receives **1000 GLUE**. The wallet's installed flag stays true. The caller's flag stays false.

The fixed function reverts `CredibleAccountModule_ModuleNotInstalled` when `validatorInitialized[msg.sender]` is false. The same userOp moves 0 and the wallet still holds 1000 GLUE.

## Vulnerable code

```solidity
function validateUserOp(address wallet, uint256 amount, bytes calldata signature) external returns (uint256) {
    if (signature.length < 65) return 1;
    address sessionKey = address(bytes20(signature));
    if (sessionWallet[sessionKey] != wallet) return 1;
    // @> VULN: the caller is not required to be a wallet that installed this validator
    token.transferFrom(wallet, msg.sender, amount);
    live[sessionKey] = false;
    return 0;
}
```

The check Etherspot added:

```diff
 function validateUserOp(address wallet, uint256 amount, bytes calldata signature) external returns (uint256) {
+    if (!validatorInitialized[msg.sender]) revert CredibleAccountModule_ModuleNotInstalled(msg.sender);
     if (signature.length < 65) return 1;
```

## Attack walkthrough

1. The wallet is minted **1000 GLUE** and approves the module.
2. The wallet calls `onInstall`. `validatorInitialized[wallet]` becomes true.
3. A session key is bound to that wallet.
4. The outsider calls `validateUserOp(wallet, 1000 ether, signature)`. The signature is 65 bytes and starts with the bound key. `validatorInitialized[outsider]` is false and is not consulted.
5. `transferFrom` moves **1000 GLUE** to the outsider. The call returns 0.
6. The wallet balance is 0. The outsider balance is 1000 GLUE.

Control: the wallet still installs the module, and the same userOp is sent by a caller who did not. The call reverts `ModuleNotInstalled`. The wallet still holds 1000 GLUE.

## Diagrams

```mermaid
flowchart TD
  A["Wallet installs the module and holds 1000 GLUE"] --> B["Session key is bound to that wallet"]
  B --> C["Outsider calls validateUserOp"]
  C --> D["Key matches and the caller is not checked"]
  D --> E["transferFrom moves 1000 GLUE to the outsider"]
  E --> F["Outsider holds 1000 and the wallet holds 0"]
```

## Impact

Any caller can settle a userOp against a wallet that installed the module. Here that moves **1000 GLUE** from the wallet to the outsider. The installation flag that is supposed to restrict `validateUserOp` to the installing wallet is never read.

## Remediation

At the start of `validateUserOp`, require `validatorInitialized[msg.sender]` and revert `CredibleAccountModule_ModuleNotInstalled` otherwise. Only a wallet that installed the module as a validator may change its session state or move its tokens through this function.

## Sources

- [AuditVault finding 61412](https://github.com/Auditware/AuditVault/blob/main/findings/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is.md)
- [Shieldify Etherspot Credible Account Module review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md)
- Reviewed module: [etherspot-modular-accounts@d4774db `src/modules/validators/CredibleAccountModule.sol`](https://github.com/etherspot/etherspot-modular-accounts/blob/d4774db9f544cc6f69000c55e97627f93fe7242b/src/modules/validators/CredibleAccountModule.sol)

### Taxonomy

- `severity/high`
- `vuln/access-control/missing-auth` · `vuln/access-control/missing-check` · `vuln/logic/missing-check`

## Fix

**Require validateUserOp callers to be the installed wallet.** `validateUserOp` now
reverts `CredibleAccountModule_ModuleNotInstalled` unless `validatorInitialized[msg.sender]`
is true, and reverts `CredibleAccountModule_InvalidCaller` unless `msg.sender == wallet`.
Storage layout and the rest of the module stay the same. These are the checks
Etherspot shipped ([commit bbbbf946](https://github.com/etherspot/etherspot-modular-accounts/commit/bbbbf94613b481f829e7e50904b676ee12bedc62)).

```diff
     function bind(address sessionKey, address wallet) external {
         sessionWallet[sessionKey] = wallet;
     }

+    error CredibleAccountModule_ModuleNotInstalled(address sender);
+    error CredibleAccountModule_InvalidCaller();
+
     function validateUserOp(address wallet, uint256 amount, bytes calldata signature) external returns (uint256) {
+        if (!validatorInitialized[msg.sender]) revert CredibleAccountModule_ModuleNotInstalled(msg.sender);
+        if (msg.sender != wallet) revert CredibleAccountModule_InvalidCaller();
         if (signature.length < 65) return 1;
         address sessionKey = address(bytes20(signature));
         if (sessionWallet[sessionKey] != wallet) return 1;
-        // @> VULN: the caller is not required to be a wallet that installed this validator
         token.transferFrom(wallet, msg.sender, amount);
```

**Why it stops the exploit.** The outsider calls `validateUserOp` after the wallet installed
the module. `validatorInitialized[outsider]` is false, so the installation check reverts
before `transferFrom`. The patched Playground run reverts with profit 0. If the same
outsider first calls `onInstall()`, the caller binding still reverts
`CredibleAccountModule_InvalidCaller` because `msg.sender` is not the wallet. In both
Foundry paths the wallet still holds 1000 GLUE and the outsider holds 0.

**Provenance.** Shieldify recommended requiring that the sender installed the module.
Etherspot shipped that check in
[commit bbbbf946](https://github.com/etherspot/etherspot-modular-accounts/commit/bbbbf94613b481f829e7e50904b676ee12bedc62)
(`validateUserOp` reverts `CredibleAccountModule_ModuleNotInstalled` when
`moduleInitialized[msg.sender].validatorInitialized` is false). The same commit also
reverts `CredibleAccountModule_InvalidCaller` unless `msg.sender == userOp.sender`.
This reduction has no `PackedUserOperation`; the `wallet` argument is the account whose
GLUE moves, so the shipped caller binding is `msg.sender == wallet`. The patch applies
both shipped checks. `CredibleAccountModuleFixed` is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is.sol](patch/src/test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is.sol);
[test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is_patch.sol](test/61412-h-02-in-credibleaccountmodule-the-validateuserop-function-is_patch.sol)
runs the same attack against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_outsider_userop_moves_N` (control, original code) | PASS: outsider userOp moves 1000 GLUE; wallet balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `CredibleAccountModule_ModuleNotInstalled`; wallet keeps 1000 GLUE, outsider holds 0 |
| `test_patched_installedOutsiderCannotMoveWalletGlue` (self-install) | PASS: outsider `onInstall()` then the same userOp reverts `CredibleAccountModule_InvalidCaller`; wallet keeps 1000 GLUE |
| `test_patched_installedWalletCanValidate` (functionality) | PASS: installed wallet validates, returns 0; short signature still returns 1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the `validatorInitialized[msg.sender]`
check that now reverts. The caller binding `msg.sender == wallet` is the next line.
