# DynamicAccount accepts `address(0)` from `ecrecover` and pays out

> **Vulnerability classes:** vuln/auth/signature-validation · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53328-h-10-validatesignature-does-not-properly-handle-address0-pa.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC moved on a zero signature |
| **Vulnerable contract** | `DynamicAccount._validateSignature` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `ecrecover` zero address compared to an unset agent |

## TL;DR

`ecrecover` of a signature with `r = 0`, `s = 0`, `v = 27` returns `address(0)`. `agents(0)` is unset, so it is also `address(0)`. `_validateSignature` returns success, and `execute` transfers 1000 USDC to the caller. The fixed account returns before the transfer when the recovered signer is `address(0)`, and the 1000 stays in the account.

## Background

Pashov Audit Group reviewed Omo on 2025-01-25 (H-10, high). `DynamicAccount._validateSignature` recovers a signer with `ECDSA.recover`. The audited helper returns the precompile's `address(0)` on an invalid signature. The next check treats that zero address as the primary agent when no agent has been set.

## The vulnerable code

```solidity
address signer = ECDSA.recover(hash, signature);
if (isAdmin(signer)) return 0;
// @> VULN: address(0) from ecrecover compares equal to the unset agents(0)
if (this.agents(0) == signer) {
    return 0;
}
```

The report's fix rejects the zero address before the agent check:

```diff
         address signer = ECDSA.recover(hash, userOp.signature);
+        if (signer == address(0)) return SIG_VALIDATION_FAILED;
         if (isAdmin(signer)) return 0;
```

## Root cause

`ecrecover` returns `address(0)` when the signature is not a valid point. An unset `agents(0)` is the same value. Comparing them with `==` accepts every invalid signature whenever the account has not registered an agent. `isAdmin(address(0))` is false, so the zero signer falls through to that comparison.

## Preconditions

- The account holds 1000 USDC.
- `agents(0)` is `address(0)`.
- The caller supplies a 65-byte signature whose `r` and `s` are zero and whose `v` is 27.

## Attack walkthrough

1. 1000 USDC is minted to the account.
2. The caller invokes `execute` with the zero signature, naming themselves as the recipient.
3. `ECDSA.recover` calls `ecrecover` and gets `address(0)`.
4. `this.agents(0)` is `address(0)`, so the comparison succeeds and validation returns 0.
5. `execute` transfers the 1000 USDC to the caller.

## Diagrams

```mermaid
flowchart TD
    A["Account holds 1000 USDC and agents 0 is unset"] --> B["Caller submits r = 0, s = 0, v = 27"]
    B --> C["ecrecover returns address 0"]
    C --> D["agents 0 equals that signer"]
    D --> E["validateSignature returns success"]
    E --> F["1000 USDC is transferred to the caller"]
```

## Impact

The caller receives 1000 USDC and the account balance is 0. No private key was used. On the fixed account the same signature is recognized as `address(0)` and the transfer is skipped, so the account still holds 1000 and the caller holds 0.

## PoC

```bash
cd 53328-h-10-validatesignature-does-not-properly-handle-address0-pa_exp
forge test -vv
```

`test_exploit_zero_signature_moves_funds` asserts the recovered signer is `address(0)`, the caller received 1000, and the account is empty. `test_control_rejects_address_zero` asserts the fixed account pays nothing and keeps the 1000.

## Fix

**Reject a recovered signer of `address(0)` in `_validateSignature`.** After `ECDSA.recover`, the function now returns `SIG_VALIDATION_FAILED` when the signer is `address(0)`. Storage layout and the external interface are unchanged. A zero signature can no longer match the unset `agents(0)`.

```diff
         address signer = ECDSA.recover(hash, signature);
+        if (signer == address(0)) return SIG_VALIDATION_FAILED; // FIX: a zero recovery is not a signer
         lastSigner = signer;
```

**Why it stops the exploit.** `ecrecover` of `r = 0`, `s = 0`, `v = 27` still returns `address(0)`. The new check returns `1` before `agents(0)` is read. `execute` then hits `require(validationData == 0, "sig")` and reverts, so no USDC is transferred. In the patch test the account is pre-funded with 1000; after the reverted `run()` that 1000 is still there and the caller holds 0. The Playground replay of the same attack also reverts with `sig` and profit 0.

**Provenance.** Pashov H-10 recommends inserting `if (signer == address(0)) return SIG_VALIDATION_FAILED;` after `ECDSA.recover` ([report](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md)). The PDF marks H-10 Resolved against fixes commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef` of `omo-protocol/omo-mvp`, but that repository returns 404, so the shipped source could not be inspected. The patch applies the finding's recommendation to this PoC's `DynamicAccount`. `DynamicAccountFixed` is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53328-h-10-validatesignature-does-not-properly-handle-address0-pa.sol](patch/src/test/53328-h-10-validatesignature-does-not-properly-handle-address0-pa.sol); [test/53328-h-10-validatesignature-does-not-properly-handle-address0-pa_patch.sol](test/53328-h-10-validatesignature-does-not-properly-handle-address0-pa_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_signature_moves_funds` (control, original code) | PASS: recovered signer is `address(0)`, caller received 1000, account emptied |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `sig`; the pre-funded account keeps 1000, caller holds 0 |
| `test_patched_validSignatureStillRejectedWhenNotAgent` (functionality) | PASS: a valid signature still recovers the real signer; a non-agent and a zero signature both revert `sig` and leave the 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed account. "Go to the fix" stops on the `address(0)` check that now returns `SIG_VALIDATION_FAILED`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53328-h-10-validatesignature-does-not-properly-handle-address0-pa.md
- Pashov report (Omo, 2025-01-25): https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md
- Quoted source: `DynamicAccount._validateSignature` as printed in that report. The client repository is not linked from the report; this file is the reduced synthetic.
