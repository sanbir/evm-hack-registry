# Session key can be consumed by another smart wallet — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/auth/signature-validation
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.md -->
<!-- date: 2025-01 -->

**AuditVault finding:** `61396` · `[H-01] Session Key Can Be Consumed by Unauthorized SCW`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Session key can be consumed by another smart wallet |
| **Protocol** | [[Etherspot]] Credibleaccountmodule Mitigation |
| **Finding** | AuditVault #61396 |
| **Report** | [https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Mitigation-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Mitigation-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The bug report describes an issue with the CredibleAccountModule contract, where there is a lack of check to verify that the session key being used belongs to the actual sender. This can lead to unauthorized consumption of session keys and bypassing of validation checks. A proof of concept is provided to demonstrate how a malicious wallet can exploit this bug. The recommendation is to add a check in the `_validateSessionKeyParams()` function to ensure that the consumer of the session is the owner of the recovered `sessionKeySigner`. The team has responded that they have fixed the issue.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Accept a session only when the consuming wallet owns the key.** `SessionModule.validate` now returns true only when the key is installed and `wallet` equals `sessionOwner[key]`. Storage layout and the `validate` interface are unchanged. This is the ownership check Etherspot shipped in [`CredibleAccountModule.validateUserOp`](https://github.com/etherspot/etherspot-modular-accounts/blob/4a48c318fa6df7e7be0f24fd8c89b6fad828441d/src/modules/validators/CredibleAccountModule.sol#L321-L325): look up the session for `msg.sender` and the recovered signer, and fail validation unless that record's `sessionKey` matches.

```diff
     function validate(bytes32 key,address wallet) external view returns(bool){
-        // @> no check that sessionKeySigner belongs to userOp.sender/msg.sender
-        return sessionOwner[key]!=address(0) && wallet!=sessionOwner[key]; } }
+        // FIX: session key may only be consumed by the wallet that owns it
+        return sessionOwner[key]!=address(0) && wallet==sessionOwner[key]; } }
```

**Why it stops the exploit.** `run()` still installs `key1` for SCW1 (`0x1111`) and calls `validate(key1, SCW2)` with SCW2 = `0x2222`. The patched comparison requires the consuming wallet to be the owner, so `validate` returns false. `harmed` stays false and `require(harmed, "owner checked")` reverts. SCW1 can still validate `key1`.

**Provenance.** Shieldify recommended `require(sd.sessionKey == sessionKeySigner)` so the consumer owns the recovered signer ([mitigation review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Mitigation-Security-Review.md)). The team marked H-01 Fixed. Fixes-review commit `4a48c318` reads `sessionData[msg.sender][sessionKeySigner]` and returns `VALIDATION_FAILED` unless `sd.sessionKey == sessionKeySigner`. This PoC's `validate` is a bool view, so the patch applies that ownership test as `wallet == sessionOwner[key]` and returns false for a foreign wallet. The same commit also reorders the `sessionData` mapping and turns a later params failure into a revert; those extra changes are not required to stop this run.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.sol](patch/src/test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.sol); [test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi_patch.sol](test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `validate(key1, SCW2)` returns true, `harmed` is set, `Proof(true)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `owner checked`; replayed setup, `validate(key1, SCW2)` is false and SCW1 still owns `key1` |
| `test_patched_ownerWalletStillValidates` (functionality) | PASS: SCW1 validates `key1`; SCW2 is rejected; an uninstalled key is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" jumps to the patched `return` in `SessionModule.validate`, where `wallet == sessionOwner[key]` is false for SCW2, so `validate(key1, SCW2)` returns false.

## How to reproduce

```bash
cd evm-hack-registry/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.md)
- [https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Mitigation-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Mitigation-Security-Review.md)
- [Synthetic test](test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Mitigation-Security-Review.md*
