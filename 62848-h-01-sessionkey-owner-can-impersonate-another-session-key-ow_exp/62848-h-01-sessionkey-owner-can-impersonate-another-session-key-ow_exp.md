# Etherspot: one session key spends another session key's claim balance

> **Vulnerability classes:** `vuln/access-control/missing-modifier` · `vuln/auth/signature-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.md -->
<!-- date: 2025-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 CLAIM moved from SK1's session to SK2's recipient |
| **Vulnerable contract** | `CredibleAccountModule._validateSingleCall` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-09 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | claim calldata is not bound to the signing session key |

## TL;DR

A smart wallet can hold several session keys. `validateUserOp` checks that the signer is one of them. `_validateSingleCall` then accepts `claim()` without reading the `sessionKey` argument. SK2 signs a claim that names SK1. Validation passes, the wallet executes it, and SK1's 1000 CLAIM is paid to SK2's recipient.

## Background

Shieldify's review of Etherspot's GasTank paymaster module, finding H-01. The blamed functions are `_validateSelector` and `_validateSingleCall` in `CredibleAccountModule.sol` at commit `9019f2a`, lines 759-766. The report's scenario is two sessions on one wallet, with SK2 consuming SK1.

## The vulnerable code

```solidity
function _validateSelector(bytes4 _selector) internal pure returns (bytes4) {
    return (_selector == this.claim.selector || _selector == IERC20.approve.selector) ? _selector : bytes4(0);
}

function _validateSingleCall(bytes calldata _callData) internal view returns (bool) {
    (address target,, bytes calldata execData) = ExecutionLib.decodeSingle(_callData[EXEC_OFFSET:]);
    bytes4 selector = _validateSelector(bytes4(execData[0:4]));
    if (selector == bytes4(0)) return false;
    if (selector == IERC20.approve.selector) return true;
    if (target != address(this)) return false;
    return true; // @> VULN: claim() is accepted without sessionKey == sessionKeySigner
}
```

`EXEC_OFFSET` is 0 in this reduction. The outer bytes are the target, the value, and the inner calldata. The selector check and the final `return true` are the audited lines.

## Root cause

The validator proves that the signer belongs to the wallet. It does not prove that the signer is the session whose balance `claim` will spend. Any sibling session can name another session in the calldata.

## Preconditions

- One smart wallet has two session keys, SK1 and SK2.
- SK1's session balance is 1000 CLAIM. SK2's is zero.
- The user operation calls `claim(SK1, recipient)` and is signed by SK2.

## Attack walkthrough

1. Credit 1000 CLAIM to SK1 and register both keys on the wallet.
2. Build claim calldata whose session argument is SK1 and whose recipient is `0x2222…2222`.
3. `validateUserOp(SK2, calldata)` sees that SK2 is a session of the wallet.
4. `_validateSelector` accepts `claim`, the target is the module, and `_validateSingleCall` returns true.
5. The wallet executes the calldata. `claim` requires the caller to be the wallet, which it is.
6. SK1's balance is zeroed and 1000 CLAIM arrives at the recipient. SK2's own session balance was never funded.

## Diagrams

```mermaid
flowchart TD
    A["SK1 holds 1000 CLAIM and SK2 holds 0"] --> B["SK2 signs claim of SK1"]
    B --> C["Signer is some session of the wallet"]
    C --> D["VULN claim is accepted with no session match"]
    D --> E["Wallet executes claim"]
    E --> F["1000 CLAIM is paid to SK2 recipient"]
```

## Impact

SK2 spends SK1's session. The recipient `0x2222…2222` receives 1000 CLAIM. SK1 did not sign, and SK2 had no claimable balance of its own. The report's impact is consumption of another session by an unauthorized session owner on the same wallet.

## Remediation

When the selector is `claim`, decode the `sessionKey` argument and require it to equal the signer. The team reported the check as fixed.

## Fix

**Require claim() to name the session key that signed the userOp.** `validateUserOp` now passes
the signer to `_validateSingleCall`, which returns false for a `claim()` whose `sessionKey`
argument is not that signer. Storage layout and the external interface are unchanged; only the
internal helper gains a parameter. This is the fix Etherspot shipped in the report's
fixes-review commit
[4d4babe](https://github.com/etherspot/etherspot-modular-accounts/blob/4d4babe5ae1db9f690ade6f8f68ca4c5f4089ffb/src/modules/validators/CredibleAccountModule.sol#L812-L825).

```diff
-    function _validateSingleCall(bytes calldata _callData) internal view returns (bool) {
+    function _validateSingleCall(address _sessionKey, bytes calldata _callData) internal view returns (bool) {
         (address target,, bytes calldata execData) = ExecutionLib.decodeSingle(_callData[EXEC_OFFSET:]);
         bytes4 selector = _validateSelector(bytes4(execData[0:4]));
         if (selector == bytes4(0)) return false;
         if (selector == IERC20.approve.selector) return true;
         if (target != address(this)) return false; // If not approve call must call this contract
-        return true; // @> VULN: claim() is accepted without sessionKey == sessionKeySigner
-        // FIX: decode the sessionKey argument and require it equals the signer.
+        if (selector == this.claim.selector) {
+            if (_sessionKey != address(bytes20(execData[16:36]))) return false; // FIX: claim() may only spend the signer's own session
+        }
+        return true;
     }
 
     function validateUserOp(address signer, bytes calldata callData) external view returns (bool) {
         if (sessionWallet[signer] != wallet) return false; // @beat:owns
-        return _validateSingleCall(callData);
+        return _validateSingleCall(signer, callData);
     }
```

`execData[16:36]` is the low 20 bytes of the first ABI word after the 4-byte selector, i.e. the
`sessionKey` argument of `claim`.

**Why it stops the exploit.** The attack needs `validateUserOp(SK2, claim(SK1, …))` to succeed.
SK2 is still a session of the wallet, but the new check compares the claimed session (SK1) with
the signer (SK2) and returns false. `run()` then reverts on its own
`require(validated, "SK2 validation passed")` before the wallet executes anything: SK1 keeps its
1000 CLAIM and `0x2222…2222` receives 0. SK1 claiming its own session still validates and pays out.

**Provenance.** Shieldify recommended checking that the claimed `sessionKey` matches the signer;
the team marked H-01 Fixed, and the fixes-review commit `4d4babe` listed in the report adds this
exact check to `_validateSingleCall` (and the same one to `_validateBatchCall`, which this PoC's
reduced module does not have). The same commit also restricts `approve()` spenders; that belongs
to a different finding and is not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.sol](patch/src/test/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.sol);
[test/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow_patch.sol](test/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_sk2_consumes_sk1_claim` (control, original code) | PASS: SK2's claim validates, 1000 CLAIM to `0x2222…2222`, SK1's session zeroed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `SK2 validation passed`; recipient 0 CLAIM; replayed step by step, `validateUserOp(SK2, claim(SK1))` is false and SK1 keeps 1000 CLAIM |
| `test_patched_ownSessionClaimStillWorks` (functionality) | PASS: SK1's own claim validates and pays 1000 CLAIM; a non-session key is rejected; `approve` still validates |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the new session-key check that
rejects SK2's claim of SK1.

## How to reproduce

```bash
cd 62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow_exp
forge test -vv
```

`test_sk2_consumes_sk1_claim` asserts validation succeeded, the recipient holds 1000 CLAIM, and SK1's session balance is zero. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.md
- Report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md
- Blamed lines: https://github.com/etherspot/etherspot-modular-accounts/blob/9019f2a78c36e74bdb1df4029672998cb4631162/src/modules/validators/CredibleAccountModule.sol#L759-L766
