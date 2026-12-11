# Etherspot CredibleAccountModule — session owner can consume a sibling session

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/auth/signature-validation
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | SESSION_ONE is consumed by SESSION_TWO; the legitimate key's allocation becomes unavailable. |
| Vulnerable contract | `SessionClaimModule.claim` in [test/62848-h-01-sessionkey-owner-impersonate-session-key-owner.sol](test/62848-h-01-sessionkey-owner-impersonate-session-key-owner.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Session signer not bound to claimed session |

## TL;DR

The module verifies that a signer belongs to the smart wallet but never checks that the session named in `claim()` is the same signer. One active session key can therefore consume another key's claim.

## Background

Wallets may have many simultaneous time-limited sessions. Each signature must authorize exactly one session identity; checking only wallet ownership is insufficient.

## The vulnerable code

```solidity
function claim(address sessionKeySigner, address requestedSession, address wallet) external {
    require(sessionWallet[sessionKeySigner] == wallet, "signer not wallet session");
    require(!claimed[requestedSession], "already claimed");
    // @> VULN: requestedSession is not required to equal sessionKeySigner.
    claimed[requestedSession] = true;
}
```

## Root cause

The authorization domain omits the session key parameter. A signature produced by SESSION_TWO is accepted for a call that names SESSION_ONE.

## Preconditions

- The smart wallet has at least two active session keys.
- The claim entrypoint accepts both the recovered signer and a caller-supplied session id.
- No equality check binds those values.

## Attack walkthrough

1. `Exploit.run()` enables `SESSION_ONE` and `SESSION_TWO` for one wallet.
2. It calls `claim(SESSION_TWO, SESSION_ONE, wallet)`.
3. `SESSION_ONE` is marked claimed while SESSION_TWO remains unused; see [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
sequenceDiagram
    participant K2 as SESSION_TWO signer
    participant M as Claim module
    participant K1 as SESSION_ONE allocation
    K2->>M: claim(signer=K2, requested=K1)
    M-->>K2: accepts wallet ownership
    M->>K1: claimed = true
    Note over K1: wrong session consumed
```

## Remediation

Decode the `claim` calldata and require its session key to equal the recovered signer before consuming state. Include the session key in the signed digest and test cross-session claims.

## Fix

**Require the claimed session to be the signer's own session key.** `claim` gains one check,
`require(requestedSession == sessionKeySigner, "session key not signer")`, on the line the VULN
comment marked. That is the only change: the storage layout, the interface and the two existing
checks are as before. This is the binding Etherspot shipped for this finding
([CredibleAccountModule at the fixes-review commit](https://github.com/etherspot/etherspot-modular-accounts/blob/4d4babe5ae1db9f690ade6f8f68ca4c5f4089ffb/src/modules/validators/CredibleAccountModule.sol#L812-L826)).

```diff
     function claim(address sessionKeySigner, address requestedSession, address wallet) external {
         require(sessionWallet[sessionKeySigner] == wallet, "signer not wallet session");
         require(!claimed[requestedSession], "already claimed");
-        // @> VULN: the requested session is not required to equal the signer.
+        require(requestedSession == sessionKeySigner, "session key not signer"); // FIX: claim only the signer's own session
         claimed[requestedSession] = true;
     }
```

**Why it stops the exploit.** The attack is `claim(SESSION_TWO, SESSION_ONE, WALLET)`: SESSION_TWO
(0x1002) is a live session of the wallet and SESSION_ONE (0x1001) is unclaimed, so the two old
checks pass. The new check compares the requested session with the signer, 0x1001 against 0x1002,
and reverts with `session key not signer` before `claimed[SESSION_ONE]` is written. `run()` reverts
with it: SESSION_ONE and SESSION_TWO both stay unclaimed. A session key can still claim its own
session.

**Provenance.** Shieldify's H-01 (review commit `9019f2a`, fixes reviewed at `4d4babe`) recommends
checking that the session key passed to `claim()` matches the signer; the team marked it Fixed.
In Etherspot's fix, `validateUserOp` passes the recovered `sessionKeySigner` into
`_validateSingleCall` / `_validateBatchCall`, which fail validation when a `claim()` call's session
key argument differs from it:

```solidity
if (selector == this.claim.selector) {
    if (_sessionKey != address(bytes20(execData[16:36]))) return false;
}
```

The PoC's `SessionClaimModule.claim` folds validation and execution into one function (the signer
and the requested session are both arguments), so the patch puts the same equality check in
`claim` itself.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62848-h-01-sessionkey-owner-impersonate-session-key-owner.sol](patch/src/test/62848-h-01-sessionkey-owner-impersonate-session-key-owner.sol);
[test/62848-h-01-sessionkey-owner-impersonate-session-key-owner_patch.sol](test/62848-h-01-sessionkey-owner-impersonate-session-key-owner_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_session_key_can_consume_sibling_session` (control, original code) | PASS: SESSION_ONE claimed by SESSION_TWO's call, SESSION_TWO unclaimed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `session key not signer`; SESSION_ONE and SESSION_TWO both unclaimed; the same cross-session claim on live sessions reverts too |
| `test_patched_ownSessionClaimStillWorks` (functionality) | PASS: each session claims itself once; `already claimed` and `signer not wallet session` still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the `claim` call, which now reverts
with `session key not signer`.

## How to reproduce

```bash
cd evm-hack-registry/62848-h-01-sessionkey-owner-impersonate-session-key-owner_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #62848](https://github.com/Auditware/AuditVault/blob/main/findings/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.md)
- [Shieldify Etherspot GasTank review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md)
- [Synthetic test](test/62848-h-01-sessionkey-owner-impersonate-session-key-owner.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md*
