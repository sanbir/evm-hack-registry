# Validator proof duplication bypasses consensus — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/bridge/missing-validation · vuln/bridge/replay
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.md -->
<!-- date: 2024-12 -->

**AuditVault finding:** `55229` · `H-2: Malicious validators will bypass consensus threshold requirements affecting the integrity of the [[SEDA]] protocol's cross-chain data verification system`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Validator proof duplication bypasses consensus |
| **Protocol** | SEDA Protocol |
| **Finding** | AuditVault #55229 |
| **Report** | [https://github.com/sherlock-audit/2024-12-seda-protocol-judging](https://github.com/sherlock-audit/2024-12-seda-protocol-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses a critical security issue with the SEDA protocol's cross-chain data verification system. The issue was discovered by a group of researchers and could potentially allow malicious validators to bypass the consensus mechanism and manipulate data on the network. The root cause of the issue was found in the code that accumulates validator voting power without checking for duplicate entries. This allows malicious validators to artificially inflate their voting power and unilaterally approve batches. The report also outlines the necessary pre-conditions for the attack and provides a proof of concept demonstrating how validators with varying levels of power can exploit the vulnerability. The report concludes with a proposed fix that involves tracking duplicate validators to prevent them from being counted more than once. The protocol team has already implemented this fi

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.sol.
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

**Reject a validator signer that is not strictly after the previous one.** `run()` still builds the two entries, then calls `_requireIncreasing` before those powers are added. Each signer must be strictly greater than the previous one, starting from zero. The three state variables stay in the same slots, and `run()` keeps its signature. `countOrdered` is the honest entry point, with signer ids separate from voting power.

```diff
         // @> votingPower += validatorProofs[i].votingPower; (no signer uniqueness)
-        votingPower=proofs[0]+proofs[1]; uniquePower=oneValidator; accepted=votingPower>=threshold; emit Proof(votingPower,uniquePower); require(accepted&&uniquePower<threshold,"duplicate rejected"); }
+        _requireIncreasing(proofs[0], proofs[1]); votingPower=proofs[0]+proofs[1]; uniquePower=oneValidator; accepted=votingPower>=threshold; emit Proof(votingPower,uniquePower); require(accepted&&uniquePower<threshold,"duplicate rejected"); }
+    error InvalidValidatorOrder();
+    /// @dev Same adjacent check SEDA shipped: each signer must be strictly greater than the previous one.
+    function _requireIncreasing(uint256 signerA, uint256 signerB) internal pure {
+        uint256 previousSigner = 0;
+        if (signerA <= previousSigner) revert InvalidValidatorOrder();
+        previousSigner = signerA;
+        if (signerB <= previousSigner) revert InvalidValidatorOrder();
+    }
+    function countOrdered(uint256 signerA, uint256 powerA, uint256 signerB, uint256 powerB) external returns (uint256 counted) {
+        _requireIncreasing(signerA, signerB);
+        counted = powerA + powerB;
+        votingPower = counted;
+        uniquePower = counted;
+        accepted = counted >= 667;
+    }
```

**Why it stops the exploit.** `run()` still submits 400 and 400. The first entry is greater than zero and becomes the previous signer. The second entry is not greater, so the call reverts with `InvalidValidatorOrder` before `votingPower = proofs[0] + proofs[1]` runs. After the revert, `votingPower` is 0, `uniquePower` is 0, and `accepted` is false. On the original code the same call counts 800, stores unique power 400, and sets `accepted`.

**Provenance.** This is the check SEDA shipped in [PR 95](https://github.com/sedaprotocol/seda-evm-contracts/pull/95) (fix commit `45ba68e`, merge `9dc4113`): `if (signer <= previousSigner) revert InvalidValidatorOrder()` before that validator's voting power is added. The audit sample used a memory mapping, which is not valid Solidity; the shipped check is the adjacent strict-order comparison, and this patch follows that. This reduction's `run()` has no separate signer field, so the duplicated entries are the signer ids. A tally under 667 leaves `accepted` false, which is how this model records the threshold. No caller list was added.

**Verified with Foundry.** [Patched source](patch/src/test/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.sol) and [patch test](test/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req_patch.sol).

```bash
cd evm-hack-registry/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: counted power 800, unique power 400, `accepted` true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `InvalidValidatorOrder`, `votingPower` 0, `uniquePower` 0, `accepted` false |
| `test_patched_strictlyIncreasingSignersReachConsensus` (functionality) | PASS: signers 1 and 2 with powers 400 and 400 count 800 and accept; 400 and 267 count 667 and accept; 400 and 266 count 666 and do not accept; a repeated signer, an unsorted pair, and signer 0 revert with the tallies left at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** shows the `signerB <= previousSigner` revert.

## How to reproduce

```bash
cd evm-hack-registry/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.md)
- [https://github.com/sherlock-audit/2024-12-seda-protocol-judging](https://github.com/sherlock-audit/2024-12-seda-protocol-judging)
- [Synthetic test](test/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.sol)

*Reference: https://github.com/sherlock-audit/2024-12-seda-protocol-judging*
