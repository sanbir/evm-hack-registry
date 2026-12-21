# Consensus accepts duplicated signers — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/bridge/missing-validation · vuln/auth/signature-validation
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.md -->
<!-- date: 2025-07 -->

**AuditVault finding:** `62106` · `H-1: `Consensus`.`checkSignatures` doesn't check duplication of signers`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Consensus accepts duplicated signers |
| **Protocol** | [[Mellow]] Flexible Vaults |
| **Finding** | AuditVault #62106 |
| **Report** | [https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses a vulnerability found in the Mellow Flexible Vaults protocol, which was discovered by multiple individuals. The issue lies in the `SignatureQueue.validateOrder` function, which checks signatures using the `Consensus.checkSignatures` function. However, this does not check for duplicated signers, allowing a malicious attacker to bypass the `threshold` check. This vulnerability can be exploited by preparing an incorrect order, obtaining one valid signature, and then using `SignatureDepositQueue` or `SignatureRedeemQueue` with duplicated signatures to successfully execute the order and gain profit. The suggested mitigation is to check for duplication of signers. The protocol team has already addressed this issue in a recent pull request.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.sol.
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

**Reject duplicate or out-of-order signers in checkSignatures.** `run()` now asks
`checkSignatures` whether the supplied list meets the threshold. That helper keeps the
original length check and then requires each signer address to be strictly greater than
the previous one. Storage layout is unchanged. The reduction gains a public
`checkSignatures(address[],uint256)` so an honest two-signer list can still be checked;
`run()` keeps the same signature. This is the fix Mellow shipped
([flexible-vaults commit bb29e5c](https://github.com/mellow-finance/flexible-vaults/commit/bb29e5c0085727a9f0bc62a90a43d12fff43e556)):
`Consensus.checkSignatures` returns false when `signatures[i - 1].signer >= signatures[i].signer`.

```diff
-        accepted=signatures.length>=threshold; uniqueSigners=1; emit Proof(signatures.length,uniqueSigners); require(accepted&&uniqueSigners<threshold,"dedup check"); }
+        accepted=checkSignatures(signatures,threshold); uniqueSigners=1; emit Proof(signatures.length,uniqueSigners); require(accepted&&uniqueSigners<threshold,"dedup check"); }
+
+    /// @dev FIX: reject duplicate or out-of-order signers, matching Consensus.checkSignatures after mellow-finance/flexible-vaults#5.
+    function checkSignatures(address[] memory signatures, uint256 threshold) public pure returns (bool) {
+        if (signatures.length == 0 || signatures.length < threshold) return false;
+        for (uint256 i = 0; i < signatures.length; i++) {
+            if (i > 0 && signatures[i - 1] >= signatures[i]) {
+                return false; // Duplicate or out-of-order signers
+            }
+        }
+        return true;
+    }
```

**Why it stops the exploit.** `run()` still builds a length-2 list whose two entries are
both `0xBEEF`. Length 2 meets the threshold of 2, so the old length-only test accepted
the list even though `uniqueSigners` is 1. The patched check sees
`signatures[0] >= signatures[1]` and returns false, so `accepted` is false.
`require(accepted && uniqueSigners < threshold, "dedup check")` then reverts. The
`Proof(supplied: 2, unique: 1)` write is rolled back, `accepted` stays false, and
`uniqueSigners` stays 0. Two distinct signers in ascending order, `0xBEEF` then
`0xCAFE`, still pass `checkSignatures` at threshold 2.

**Provenance.** Sherlock H-1 recommended checking for duplicated signers. Mellow shipped
the strictly-increasing signer check in `Consensus.checkSignatures`
([PR 5](https://github.com/mellow-finance/flexible-vaults/pull/5), commit bb29e5c).
This PoC models signatures as addresses and does not recover ECDSA signatures, so the
patch applies that same comparison to the reduction. The extra public helper is the
reduction's stand-in for `Consensus.checkSignatures`; the real protocol already had
that function.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.sol](patch/src/test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.sol);
[test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig_patch.sol](test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof(supplied: 2, unique: 1)`; length 2 is accepted with one unique signer |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `dedup check`; `accepted` is false and `uniqueSigners` is 0 |
| `test_patched_uniqueOrderedSignersStillAccepted` (functionality) | PASS: `0xBEEF` then `0xCAFE` is accepted at threshold 2; duplicates, reverse order, and a length-1 list are rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `checkSignatures` returning
false for the repeated `0xBEEF` signer.

## How to reproduce

```bash
cd evm-hack-registry/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.md)
- [https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging)
- [Synthetic test](test/62106-h-1-consensuschecksignatures-doesnt-check-duplication-of-sig.sol)

*Reference: https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging*
