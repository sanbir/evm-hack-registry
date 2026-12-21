# Etherspot ResourceLockValidator — replayable signature proof

> **Vulnerability classes:** vuln/bridge/replay · vuln/auth/signature-replay
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61409-c-07-in-resourcelockvalidator-the-validateuserop-function-is.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | The same resource-lock call executes twice; no live funds are moved in this synthetic. |
| Vulnerable contract | `ResourceLockValidator.validate` (reduced in [test/61409-c-07-resource-lock-validator-signature-proof-replay.sol](test/61409-c-07-resource-lock-validator-signature-proof-replay.sol)) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` (configured runner caller) |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Replayable proof / missing nonce or consumed-proof state |

## TL;DR

The validator checks a ResourceLock Merkle proof but never consumes it. EntryPoint can therefore submit the same call data with a different nonce, and the wallet executes the signed action repeatedly.

## Background

ResourceLock authorization is intentionally narrower than ordinary account nonce validation. It must bind a proof to a one-time call (or maintain a nonce/consumed set) before returning validation success.

## The vulnerable code

The synthetic preserves the audited operation with an `@> VULN` marker:

```solidity
function validate(bytes32 proof, uint256 /*nonce*/) external returns (bool) {
    validations++;
    // @> VULN: proof is accepted without recording it as consumed.
    return proof != bytes32(0);
}
```

Full source: [test/61409-c-07-resource-lock-validator-signature-proof-replay.sol](test/61409-c-07-resource-lock-validator-signature-proof-replay.sol).

## Root cause

The validator treats the EntryPoint nonce as sufficient even though the signed hash is reconstructed from ResourceLock call data only. No proof hash is stored as consumed, so a fresh nonce does not create a fresh authorization.

## Preconditions

- A wallet has installed the ResourceLock validator and a valid signed proof exists.
- The EntryPoint accepts a subsequent nonce for the same call data.
- The validator is reached without a one-time proof/nonce check.

## Attack walkthrough

1. `Exploit.run()` validates `PROOF` with nonce `0` and executes the wallet.
2. It submits the identical `PROOF` with nonce `1`; `validate` returns true again.
3. The wallet execution counter reaches `2`, proving replay. The passing assertion is recorded at [output.txt:355](output.txt#L355).

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as ResourceLockValidator
    participant W as Wallet
    A->>V: validate(PROOF, nonce 0)
    V-->>A: success (proof not consumed)
    A->>W: execute(PROOF)
    A->>V: validate(PROOF, nonce 1)
    V-->>A: success again
    A->>W: execute(PROOF) again
```

## Remediation

Hash the nonce into the signed ResourceLock authorization and reject a proof hash already present in a consumed mapping. Mark it consumed atomically before executing the call.

## Fix

**Consume a ResourceLock proof on first successful validation.** `validate()` now reverts with `ProofAlreadyConsumed` when `consumed[proof]` is already set, and marks the proof consumed before returning success. The existing `consumed` mapping is used; storage layout and the external interface stay the same. This is the consumed-`bidHash` check Etherspot shipped ([commit bbbbf946](https://github.com/etherspot/etherspot-modular-accounts/commit/bbbbf94613b481f829e7e50904b676ee12bedc62)).

```diff
     mapping(bytes32 => bool) public consumed;
     uint256 public validations;
 
+    error ProofAlreadyConsumed(bytes32 proof);
+
     function validate(bytes32 proof, uint256 /*nonce*/) external returns (bool) {
         validations++;
         // @> VULN: proof is accepted without recording it as consumed.
-        return proof != bytes32(0);
+        if (consumed[proof]) revert ProofAlreadyConsumed(proof);
+        if (proof == bytes32(0)) return false;
+        consumed[proof] = true;
+        return true;
     }
```

**Why it stops the exploit.** The first `validate(PROOF, 0)` still succeeds, marks `consumed[PROOF]`, and the wallet executes once. The second call with nonce `1` hits the consumed check and reverts with `ProofAlreadyConsumed`. `run()` rolls back, so the patched playground run records a revert and profit 0. After a successful first use outside that rolled-back call, `executions` stays 1.

**Provenance.** Shieldify recommended a nonce or treating the signature as consumed. Etherspot shipped `consumedBidHash[wallet][bidHash]`: revert `RLV_BidHashAlreadyConsumed` if the bid hash is already set, then mark it consumed on successful signature recovery. The patch applies that check to this PoC's `validate()`, using the mapping the reduction already declared and the reduced error name `ProofAlreadyConsumed`. The write-up Remediation also mentions hashing the nonce into the signed authorization; the protocol's shipped fix consumes the bid hash instead.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61409-c-07-resource-lock-validator-signature-proof-replay.sol](patch/src/test/61409-c-07-resource-lock-validator-signature-proof-replay.sol); [test/61409-c-07-resource-lock-validator-signature-proof-replay_patch.sol](test/61409-c-07-resource-lock-validator-signature-proof-replay_patch.sol) runs the same `Exploit` against it. The control is the original PoC test.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_signature_proof_replays_with_new_nonce` (control, original code) | PASS: the same proof validates at nonce 0 and nonce 1; `executions` reaches 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ProofAlreadyConsumed`; after a first use, replay with nonce 1 reverts and `executions` stays 1 |
| `test_patched_firstProofAndWalletExecuteStillWork` (honest flow) | PASS: a fresh proof validates and the wallet executes; a zero proof is rejected; a different proof still validates |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed validator. "Go to the fix" stops on the second `validate(PROOF, 1)` call, which now reverts.

## How to reproduce

```bash
cd evm-hack-registry/61409-c-07-resource-lock-validator-signature-proof-replay_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #61409](https://github.com/Auditware/AuditVault/blob/main/findings/61409-c-07-in-resourcelockvalidator-the-validateuserop-function-is.md)
- [Shieldify Etherspot review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md)
- [Synthetic test](test/61409-c-07-resource-lock-validator-signature-proof-replay.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md*
