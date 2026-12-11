# Etherspot CredibleAccountModule — session-key approval drains the wallet

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/logic/missing-validation
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | A session key approves itself and transfers all 1,000 synthetic wallet tokens. |
| Vulnerable contract | `CredibleAccountModule.validateApproval` in [test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol](test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Unrestricted ERC20 approve spender |

## TL;DR

Session-key call validation allows any ERC20 `approve` target. The key owner chooses itself as spender, then calls `transferFrom` to remove every token held by the smart wallet rather than only the locked allocation.

## Background

CredibleAccountModule sessions are intended to constrain both callable selectors and token amounts. `approve` is safe only when the spender is the module and the amount is bounded by the session.

## The vulnerable code

```solidity
function validateApproval(address /*spender*/, uint256 /*amount*/) external pure returns (bool) {
    // @> VULN: approve calls are accepted without requiring the module as spender.
    return true;
}
```

See the complete reduction in [test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol](test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol).

## Root cause

The selector allowlist treats all `approve` calls as equivalent and does not decode the spender (or amount). A valid session signature consequently grants an unlimited delegated-transfer primitive.

## Preconditions

- The smart wallet holds ERC20 tokens.
- A session key can submit an `approve` call.
- The validator does not require the module as spender or enforce the locked amount.

## Attack walkthrough

1. `Exploit.run()` mints 1,000 units to `SmartWallet`.
2. The session call approves the attacker contract for 1,000 units.
3. `transferFrom` moves the full balance; the passing assertion is at [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart LR
    W[Smart wallet: 1000 tokens] -->|session approve attacker| A[Attacker spender]
    A -->|transferFrom| D[Wallet balance 0]
```

## Remediation

Decode every approve call, require `spender == address(CredibleAccountModule)`, and cap the approved amount to the session's locked token amount. Apply the same validation to batch execution.

## Fix

**Only accept a session approve whose spender is the module itself.** `validateApproval()` now
reads the requested spender and returns `spender == address(this)`. This is the check Etherspot
shipped in `CredibleAccountModule` ([commit c82e4a1](https://github.com/etherspot/etherspot-modular-accounts/commit/c82e4a1a6ae093492ffc96793a0b06040f2480a5),
`_validateApproveCall()`, called from both `_validateSingleCall()` and `_validateBatchCall()`).
The interface is unchanged (the function changes from `pure` to `view`) and nothing else in the file changes.

```diff
 contract CredibleAccountModule {
-    function validateApproval(address /*spender*/, uint256 /*amount*/) external pure returns (bool) {
-        // @> VULN: approve calls are accepted without requiring the module as spender.
-        return true;
+    function validateApproval(address spender, uint256 /*amount*/) external view returns (bool) {
+        // FIX: a session may only approve the module itself as spender (Etherspot commit c82e4a1).
+        return spender == address(this);
     }
 }
```

**Why it stops the exploit.** The attack needs the wallet to approve the attacker contract, so
that `transferFrom` can then pull the balance. With the fix, the session's approve for the
attacker fails validation and `SmartWallet.executeApprove()` reverts with
`session call rejected`. No allowance is set, `transferFrom` never runs, and the wallet keeps all
1,000 tokens. An approve with the module as spender still goes through.

**Provenance.** Shieldify recommended decoding the approve calldata and requiring the
`CredibleAccountModule` address as spender in both validation paths; the report marks C-01
fixed (fixes review at commit `4d4babe`). Etherspot's fix checks the spender only and does not
cap the approved amount, so the patch does the same. The Remediation section above also asks for
an amount cap; that part is not in the shipped fix. The PoC reduces the single and batch paths to
one `validateApproval()`, so the check is applied there once.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol](patch/src/test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol);
[test/62847-c-01-sessionkey-owner-drain-smart-wallet_patch.sol](test/62847-c-01-sessionkey-owner-drain-smart-wallet_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_session_owner_can_drain_unlocked_wallet_tokens` (control, original code) | PASS: attacker drains 1,000 tokens, wallet balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `session call rejected`; attacker gets 0 tokens and no allowance |
| `test_patched_foreignSpenderRejected` (any non-module spender) | PASS: approve rejected, `transferFrom` reverts, wallet keeps 1,000 |
| `test_patched_approveModuleStillWorks` (honest flow) | PASS: approve of the module for 100 succeeds; the module pulls 100, wallet keeps 900 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the wallet call that is now rejected.

## How to reproduce

```bash
cd evm-hack-registry/62847-c-01-sessionkey-owner-drain-smart-wallet_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #62847](https://github.com/Auditware/AuditVault/blob/main/findings/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.md)
- [Shieldify Etherspot GasTank review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md)
- [Synthetic test](test/62847-c-01-sessionkey-owner-drain-smart-wallet.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md*
